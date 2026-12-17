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
state_dir="${XDG_STATE_HOME:-${HOME:-/tmp}/.local/state}/claude-auto-merge"
settled="$state_dir/$session"
[ -n "$session" ] || settled=/dev/null # no id: nothing to share between sessions
[ -n "$transcript" ] && [ -r "$transcript" ] || exit 0

# Most turns open no PR; leave before parsing the whole transcript.
grep -qE 'pulls|pr +(create|new)|create_pull_request|createPullRequest' "$transcript" || exit 0

# A create is `gh pr create`, an MCP create_pull_request, or `gh api …/pulls`
# with a body (gh api posts as soon as a field is given). The URL in its result
# is the proof the PR exists; a failed create prints none.
# shellcheck disable=SC2016 # jq program, not shell
# Each line is parsed alone (-R, fromjson?), so a broken or half-written line
# drops only itself and not every line after it.
urls=$(jq -rR '
  def text: if type == "string" then . elif type == "array" then map(.text? // "") | join("\n") else tostring end;
  # gh where a command can start: a line, a space, ( { / ` or a ; & | joint.
  def gh(p): test("(^|[ ({/`\n;&|])gh +" + p);
  def creates:
    ((.name // "" | tostring) | test("create_pull_request$"))
    # A mention in a grep or an echo counts too: one needless hold costs a
    # sentence, a missed create the point.
    or ((.input.command? // "" | tostring) as $c
      | ($c | gh("pr +(create|new)"))
        or (($c | gh("api +graphql")) and ($c | test("createPullRequest")))
        # A POST to pulls: a method, or a field only a PR create sends (so a
        # `| cut -f1` or `awk -F/` after a read is not one).
        or (($c | gh("api ")) and ($c | test("repos/[^/ ]+/[^/ ]+/pulls([^/0-9]|$)"))
          and ($c | test("(-X|--method)[ =]*[\"\u0027]?post"; "i")
            or test("-[fF] *[\"\u0027]?(title|head|base|body|draft|issue)=|--raw-field|--field|--input"))
          # A GET is a read, unless a field only a create sends is there too.
          and (($c | test("(-X|--method)[ =]*[\"\u0027]?get"; "i") | not)
            or ($c | test("-[fF] *[\"\u0027]?(title|body|draft|issue)=")))));
  fromjson? // empty | objects
  | select(.type == "assistant" or .type == "user") | (.timestamp // "" | tostring) as $ts
  | .message.content? // empty | if type == "array" then .[] else empty end
  | if .type == "tool_use" and creates then "use \(.id) \($ts[0:16])"
    elif .type == "tool_result" then "result \(.tool_use_id) \(.content | text | gsub("[\r\n]"; " "))"
    else empty end
' "$transcript" 2>/dev/null | awk '
  # A PR the create made was created no earlier than the minute it was sent,
  # less ten minutes for a local clock running ahead of the GitHub one.
  function earlier(t,  y, mo, d, h, mi) {
    if (t !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]$/) return ""
    y = substr(t, 1, 4) + 0; mo = substr(t, 6, 2) + 0; d = substr(t, 9, 2) + 0
    h = substr(t, 12, 2) + 0; mi = substr(t, 15, 2) - 10
    if (mi < 0) { mi += 60; h-- }
    if (h < 0) { h += 24; d-- }
    if (d < 1) {
      if (--mo < 1) { mo = 12; y-- }
      d = (mo == 2) ? ((y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)) ? 29 : 28) \
        : (mo == 4 || mo == 6 || mo == 9 || mo == 11) ? 30 : 31
    }
    return sprintf("%04d-%02d-%02dT%02d:%02d", y, mo, d, h, mi)
  }
  $1 == "use" { want[$2] = 1; since[$2] = earlier($3); next }
  $1 == "result" && want[$2] {
    # Every PR URL: which one the create made is told apart below by author
    # and creation time, not guessed from where it sits in the output.
    line = $0
    # A refused create names the PR that already exists; that one is not ours.
    gsub(/already exists:[ ]*https:\/\/github\.com\/[^\/ "]+\/[^\/ "]+\/pull\/[0-9]+/, "", line)
    while (match(line, /https:\/\/github\.com\/[^\/ "]+\/[^\/ "]+\/pull\/[0-9]+/)) {
      print NR, substr(line, RSTART, RLENGTH), since[$2]; line = substr(line, RSTART + RLENGTH)
    }
  }' | sort -s -k1,1nr | awk '
  # A URL printed again by a later create keeps the earliest create time.
  { if (!($2 in s)) { order[++n] = $2; s[$2] = $3 } else if ($3 != "" && (s[$2] == "" || $3 < s[$2])) s[$2] = $3 }
  END { for (i = 1; i <= n; i++) print order[i], s[order[i]] }')
# "URL since" lines, the newest create first (the one most likely still
# missing auto-merge), and within one create in the order it printed them.
[ -n "$urls" ] || exit 0
mkdir -p "$state_dir" 2>/dev/null
# A session's files are useless once it is over; a month is long past that.
find "$state_dir" -type f -mtime +30 -exec rm -f {} + 2>/dev/null
touch "$settled" 2>/dev/null || settled=/dev/null # unwritable: hold once a turn, as without the file
# Drop settled PRs before the cap, so a PR opened late is not crowded out.
urls=$(grep -vFf <(sed 's/$/ /' "$settled") <<<"$urls" 2>/dev/null)
# Drafts seen before go last: they are looked up every turn and must not
# take the lookups of a ready PR.
drafts="$settled.drafts"
[ "$settled" != /dev/null ] && touch "$drafts" 2>/dev/null || drafts=/dev/null
urls=$({ grep -vFf <(sed 's/$/ /' "$drafts") <<<"$urls"; grep -Ff <(sed 's/$/ /' "$drafts") <<<"$urls"; } 2>/dev/null)
[ -n "$urls" ] || exit 0

# Only a PR the create made: a URL its output printed may be an older PR or
# anyone's, and the agent must not be told to arm it. So the PR must be this
# account's and created no earlier than the minute of the create. When the
# account cannot be read (an app token), hold nothing rather than guess: such
# a setup gets no reminder.
budget=${CLAUDE_AUTO_MERGE_BUDGET:-12} # seconds; tests set 0
me=$(gh api user --jq .login 2>/dev/null)
[ -n "$me" ] || exit 0
missing="" settle="" looked=0 known=" " # known: "o/r=true " per repo already asked
while read -r url since; do
  [ -n "$since" ] || continue # the create has no time: unknown, ask again next turn
  # Stop well inside the 20 s hook timeout, so a slow link still writes what
  # was learned and the rest is asked next turn rather than never.
  [ "$looked" -lt 8 ] && [ "$SECONDS" -lt "$budget" ] || break
  looked=$((looked + 1))
  path=${url#https://github.com/}
  repo=${path%/pull/*} num=${path##*/}
  state=$(gh api "repos/$repo/pulls/$num" \
    --jq '[.state, .merged, (.auto_merge != null), .draft,
      ([.labels[].name] | index("review: required") != null), .user.login, .created_at[0:16]] | @tsv' \
    2>/dev/null) || continue
  created=${state##*$'\t'} state=${state%$'\t'*}
  author=${state##*$'\t'} state=${state%$'\t'*}
  if [ "$author" != "$me" ] || [[ "$created" < "$since" ]]; then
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
