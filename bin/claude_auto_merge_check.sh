#!/bin/bash
# Claude Code Stop hook (registered by bin/install_claude_pr_hooks.sh, and by
# settings-cloud.json in a container): before a turn ends, find the pull
# requests this session opened and stop once if one is still open without
# auto-merge in a repo that allows it. A PR left that way waits for the owner
# to say "merge it", the most repeated ask an agent puts on them.
#
# Claude Code sends {transcript_path, stop_hook_active, session_id} on stdin and reads
# {"decision": "block", "reason": …} back; printing nothing lets the turn end.
# It holds each PR at most once a session and never twice in a turn
# (stop_hook_active), so a PR the repo's rules keep for a human costs the agent
# one sentence. A PR once settled (auto-merge on, closed, held once, or in a repo
# without auto-merge) is remembered per session, so later turns skip gh: a Stop
# hook is waited on, and each gh call is a network round trip.
set -uo pipefail

command -v jq >/dev/null 2>&1 || exit 0
command -v gh >/dev/null 2>&1 || exit 0

payload=$(cat)
[ "$(jq -r '.stop_hook_active // false' <<<"$payload" 2>/dev/null)" = "true" ] && exit 0
transcript=$(jq -r '.transcript_path // empty' <<<"$payload" 2>/dev/null)
session=$(jq -r '.session_id // empty' <<<"$payload" 2>/dev/null | tr -cd 'A-Za-z0-9_-')
state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/claude-auto-merge"
settled="$state_dir/$session"
[ -n "$session" ] || settled=/dev/null # no id: nothing to share between sessions
[ -n "$transcript" ] && [ -r "$transcript" ] || exit 0

# Most turns open no PR; leave before parsing the whole transcript.
grep -qE 'pulls|pr +create|create_pull_request|createPullRequest' "$transcript" || exit 0

# A create is `gh pr create`, an MCP create_pull_request, or `gh api …/pulls`
# with a body (gh api posts as soon as a field is given). The URL in its result
# is the proof the PR exists; a failed create prints none.
# shellcheck disable=SC2016 # jq program, not shell
urls=$(jq -r '
  def text: if type == "string" then . elif type == "array" then map(.text? // "") | join("\n") else tostring end;
  def creates:
    ((.name // "" | tostring) | test("create_pull_request$"))
    # gh counts where a command can start it. A mention in a grep or an echo
    # counts too: one needless hold costs a sentence, a missed create the point.
    or ((.input.command? // "" | tostring) as $c
      | ($c | test("(^|[ ({/`\n])gh +pr +create"))
        or (($c | test("(^|[ ({/`\n])gh +api +graphql")) and ($c | test("createPullRequest")))
        # A POST to pulls: a method, or a field only a PR create sends (so a
        # `| cut -f1` or `awk -F/` after a read is not one).
        or (($c | test("(^|[ ({/`\n])gh +api ")) and ($c | test("repos/[^/ ]+/[^/ ]+/pulls([^/0-9]|$)"))
          and ($c | test("(-X|--method)[ =]*[\"\u0027]?post"; "i")
            or test("-[fF] *[\"\u0027]?(title|head|base|body|draft|issue)=|--raw-field|--field|--input"))
          # A GET is a read, unless a field only a create sends is there too.
          and (($c | test("(-X|--method)[ =]*[\"\u0027]?get"; "i") | not)
            or ($c | test("-[fF] *[\"\u0027]?(title|body|draft|issue)=")))));
  select(.type == "assistant" or .type == "user") | .message.content? // empty
  | if type == "array" then .[] else empty end
  | if .type == "tool_use" and creates then "use \(.id)"
    elif .type == "tool_result" then "result \(.tool_use_id) \(.content | text | gsub("\r"; "") | gsub("\n"; "\u001e"))"
    else empty end
' "$transcript" 2>/dev/null | awk '
  $1 == "use" { want[$2] = 1; next }
  $1 == "result" && want[$2] {
    # gh pr create prints each URL on a line of its own; take them all.
    out = $0; sub(/^result [^ ]* /, "", out)
    n = split(out, lines, "\036"); bare = 0
    for (i = 1; i <= n; i++)
      if (lines[i] ~ /^ *https:\/\/github\.com\/[^\/ "]+\/[^\/ "]+\/pull\/[0-9]+ *$/) {
        bare = 1
        # A refused create names, on the next line, the PR that already exists.
        if (i > 1 && lines[i - 1] ~ /already exists: *$/) continue
        u = lines[i]; gsub(/ /, "", u); print u
      }
    if (bare) next
    # A PR JSON names itself first as html_url, before a body that may quote
    # other PRs.
    if (match($0, /"html_url": *"https:\/\/github\.com\/[^\/ "]+\/[^\/ "]+\/pull\/[0-9]+/)) {
      own = substr($0, RSTART, RLENGTH); sub(/.*"/, "", own); print own; next
    }
    line = $0; last = ""
    # A refused create names the PR that already exists; that one is not ours.
    gsub(/already exists:[ ]*https:\/\/github\.com\/[^\/ "]+\/[^\/ "]+\/pull\/[0-9]+/, "", line)
    while (match(line, /https:\/\/github\.com\/[^\/ "]+\/[^\/ "]+\/pull\/[0-9]+/)) {
      last = substr(line, RSTART, RLENGTH); line = substr(line, RSTART + RLENGTH)
    }
    if (last != "") print last
  }' | awk '!seen[$0]++ { u[++n] = $0 } END { while (n) print u[n--] }')
# Newest first: the PR opened last is the one most likely still missing auto-merge.
[ -n "$urls" ] || exit 0
mkdir -p "$state_dir" 2>/dev/null
# A session's files are useless once it is over; a month is long past that.
find "$state_dir" -type f -mtime +30 -exec rm -f {} + 2>/dev/null
touch "$settled" 2>/dev/null || settled=/dev/null # unwritable: hold once a turn, as without the file
# Settled PRs first, so a PR opened late is not crowded out.
urls=$(grep -vxFf "$settled" <<<"$urls" 2>/dev/null)
# Drafts seen before go last: they are looked up every turn and must not
# take the lookups of a ready PR.
drafts="$settled.drafts"
[ "$settled" != /dev/null ] && touch "$drafts" 2>/dev/null || drafts=/dev/null
urls=$({ grep -vxFf "$drafts" <<<"$urls"; grep -xFf "$drafts" <<<"$urls"; } 2>/dev/null)
[ -n "$urls" ] || exit 0

# Only a PR this account opened: a URL some output printed may be anyone's,
# and the agent must not be told to arm a stranger's PR. Unknown: hold none.
me=$(gh api user --jq .login 2>/dev/null)
[ -n "$me" ] || exit 0
missing="" settle="" looked=0 known=" " # known: "o/r=true " per repo already asked
while IFS= read -r url; do
  # Eight PR lookups and their repos (asked once each) fit the 20 s timeout.
  [ "$looked" -lt 8 ] || break
  looked=$((looked + 1))
  path=${url#https://github.com/}
  repo=${path%/pull/*} num=${path##*/}
  state=$(gh api "repos/$repo/pulls/$num" \
    --jq '[.state, .merged, (.auto_merge != null), .draft,
      ([.labels[].name] | index("review: required") != null), .user.login] | @tsv' 2>/dev/null) || continue
  author=${state##*$'\t'} state=${state%$'\t'*}
  if [ "$author" != "$me" ]; then
    echo "$url" >>"$settled"
    continue
  fi
  # No longer a draft: drop it from the drafts list so it is not put last.
  if [ "$drafts" != /dev/null ] && [ "$(cut -f4 <<<"$state")" != true ]; then
    { grep -vxF "$url" "$drafts" || :; } >"$drafts.tmp" && mv "$drafts.tmp" "$drafts"
  fi 2>/dev/null
  case "$state" in
    "$(printf 'open\tfalse\tfalse\ttrue\tfalse')") # may still become ready
      grep -qxF "$url" "$drafts" 2>/dev/null || echo "$url" >>"$drafts"
      continue
      ;;
    "$(printf 'open\tfalse\tfalse\tfalse\tfalse')") ;;
    # review: required (docs/routine-prs.md) waits for the owner by design.
    *) echo "$url" >>"$settled"; continue ;; # no notice due, so safe to keep at once
  esac
  case "$known" in
    *" $repo=true "*) allow=true ;;
    *" $repo=false "*) allow=false ;;
    *" $repo=unknown "*) continue ;;
    *)
      allow=$(gh api "repos/$repo" --jq .allow_auto_merge 2>/dev/null) || continue # unknown: ask again next turn
      # null when the token cannot read the setting: unknown, not a no.
      case "$allow" in true | false) ;; *)
        known="$known$repo=unknown "
        continue
        ;;
      esac
      known="$known$repo=$allow "
      ;;
  esac
  settle="$settle$url"$'\n'
  [ "$allow" = "true" ] || continue
  missing="${missing:+$missing }$url"
done <<<"$urls"
# Held PRs are written only now, so a hook killed by its timeout loses no notice.
printf %s "$settle" >>"$settled"
[ -n "$missing" ] || exit 0

if [ "${CLAUDE_CODE_REMOTE:-}" = "true" ]; then
  how='gh api -X PUT repos/OWNER/REPO/pulls/N/ccr/auto_merge -f merge_method=squash'
else
  how='gh pr merge N --repo OWNER/REPO --auto --squash'
fi
jq -cn --arg urls "$missing" --arg how "$how" '{
  decision: "block",
  reason: ("This session opened \($urls) without auto-merge, in a repo that allows it. "
    + "Turn it on now (`\($how)`) so the owner is not asked to merge; if you marked it ready this turn, "
    + "wait until its new CI run has started, or checks skipped as a draft count as passed. "
    + "Leave it off, and say so in one sentence of your reply, if the repo keeps this PR for a human: "
    + "it loosens a check, publishes private material, or the repo rules say the owner reads it; "
    + "or if this session did not open it (its URL was only in some output).")
}'
