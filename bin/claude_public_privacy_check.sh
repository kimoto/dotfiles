#!/bin/bash
# Claude Code PreToolUse hook: before the agent publishes text to a public
# GitHub repo (a PR, an issue, a comment, a release), a second model reads
# that text and blocks the call if it gives away the owner's private life —
# employer, home, health, family, hours, private repo names.
#
# Commits and pushes are judged by git itself (git_hook_claude_privacy.sh),
# which knows the repo and the push target; this hook takes them only when
# git will not: --no-verify, or a Git or config without the hook. Then it
# can only read the command text, and judges the session's repo or -C.
#
# ★A model and not a word list: any list of what must not be said says it,
#  and lives somewhere it can leak from. The cost is that the judgement is
#  help, not proof: it can miss, and the agent's own care comes first.
# ⚠️ Fails open — no claude CLI, no network, a reply it cannot parse: a guard
#    that blocks every push on a machine where it cannot run gets removed.
#
# Takes a few seconds, and only on a write to a public repo; every other call
# leaves before the model is asked (latency.md: the wait is the check).
set -uo pipefail

# gh_reads_only <command>: every gh call in it only reads, so it publishes
# nothing and the reviewer's minute is spent for nothing. Listed are the reads;
# a subcommand not listed counts as a write, so a new one is still judged. A gh
# this cannot see the start of (after xargs, an env prefix, a do) counts as a
# write too.
gh_reads_only() {
  local call calls words
  calls=$(grep -oE '(^|[;&|(])[[:space:]]*gh[[:space:]][^;&|)]*' <<<"$1" | sed -E 's/^[;&|(]?[[:space:]]*//')
  words=$(grep -oE '(^|[^A-Za-z0-9_./-])gh[[:space:]]' <<<"$1" | wc -l)
  [ "$(printf '%s\n' "$calls" | grep -c .)" -eq "$words" ] || return 1
  while IFS= read -r call; do
    if [[ $call =~ ^gh[[:space:]]+api([[:space:]]|$) ]]; then
      # GET unless a method says otherwise; fields make gh default to POST.
      # The leading .* makes the match the last method flag, the one gh uses.
      if [[ $call =~ .*(-X|--method)[[:space:]=]*([A-Za-z]+) ]]; then
        [[ ${BASH_REMATCH[2]} =~ ^(GET|get|HEAD|head)$ ]] || return 1
      elif [[ $call =~ [[:space:]](-[fF]|--field|--raw-field|--input) ]]; then
        return 1
      fi
    else
      [[ $call =~ ^gh[[:space:]]+(pr|issue|release)[[:space:]]+([a-z]+) ]] || return 1
      case ${BASH_REMATCH[2]} in view | list | status | diff | checks | checkout | download) ;; *) return 1 ;; esac
    fi
  done <<<"$calls"
}

# repo_words <text>: "owner repo" for each repo gh would read from it: an API
# path (repos/OWNER/REPO, or a full URL to one), and -R/--repo or GH_REPO
# (a scheme and HOST/ before OWNER/REPO are dropped).
repo_words() {
  grep -oE '[[:space:]](https://[^/[:space:]]+)?/?repos/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+' <<<"$1" |
    sed -E 's#^[[:space:]](https://[^/]+)?/?repos/##; s#/# #'
  grep -oE '((-R|--repo)[[:space:]=]+|GH_REPO=)[^[:space:];&|()]+' <<<"$1" |
    sed -E 's#^(-R|--repo)[[:space:]=]+##; s#^GH_REPO=##; s#^[a-z]+://##; s#/+$##
      s#^[^/]*\.[^/]*/([^/]+/[^/]+)$#\1#; s#/# #'
}

# url_repos <text>: "owner repo" of each github.com PR or issue URL in it.
url_repos() {
  grep -oE 'github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/(pull|issues)/' <<<"$1" |
    sed -E 's#^github\.com/##; s#/(pull|issues)/$##; s#/# #'
}

# gh_write_targets <command> <default>: "owner repo" for each gh call in it
# that writes: the repo its API path names, else its -R, else the default (the
# checkout's). When a gh cannot be lined up with its call (after xargs, an env
# prefix), every repo named anywhere counts, and the default too.
gh_write_targets() {
  local call calls t seen
  calls=$(grep -oE '(^|[;&|(])[[:space:]]*gh[[:space:]][^;&|)]*' <<<"$1" | sed -E 's/^[;&|(]?[[:space:]]*//')
  seen=$(grep -oE '(^|[^A-Za-z0-9_./-])gh[[:space:]]' <<<"$1" | wc -l)
  if [ "$(printf '%s\n' "$calls" | grep -c .)" -ne "$seen" ]; then
    printf '%s\n' "$2"
    repo_words " $1"
  fi
  while IFS= read -r call; do
    if [ -z "$call" ] || gh_reads_only "$call"; then continue; fi
    # Only gh api reads a repo from its words; a title or body may name one.
    t=""
    [[ $call =~ ^gh[[:space:]]+api[[:space:]] ]] && t=$(repo_words "$call" | head -n 1)
    [ -n "$t" ] || t=$(repo_words "$(grep -oE '(-R|--repo)[[:space:]=]+[^[:space:]]+' <<<"$call")" | head -n 1)
    printf '%s\n' "${t:-$2}"
    # A PR or issue named by URL is in that repo. Text may name one too, so it
    # adds a repo to judge and never takes one away.
    [[ $call =~ ^gh[[:space:]]+api[[:space:]] ]] || url_repos "$call"
  done <<<"$calls"
}

# collect: print the text this call would publish; exit 0 when it publishes
# nothing to a public repo.
collect() {
  local payload=$1 tool ran cmd cwd bare dir root target owner repo f kind=""
  tool=$(jq -r '.tool_name // empty' <<<"$payload" 2>/dev/null | tr -d '\r')
  cwd=$(jq -r '.cwd // empty' <<<"$payload" 2>/dev/null | tr -d '\r')

  # PowerShell: Claude Code's other shell tool on Windows, where git and gh
  # are typed the same way.
  if [ "$tool" != Bash ] && [ "$tool" != PowerShell ]; then
    # A GitHub write names its repo; reads say nothing.
    case "$tool" in
      mcp__*github*__get_* | mcp__*github*__list_* | mcp__*github*__search_* | mcp__*github*__*_read) exit 0 ;;
      mcp__*github*) ;;
      *) exit 0 ;;
    esac
    owner=$(jq -r '.tool_input.owner // empty' <<<"$payload" | tr -d '\r')
    repo=$(jq -r '.tool_input.repo // empty' <<<"$payload" | tr -d '\r')
    [ -n "$owner" ] && [ -n "$repo" ] && is_public "$owner" "$repo" || exit 0
    # The reviewer reads only what can be prose: the merge fields are a number,
    # a SHA and a method, and judged alone they were flagged. A call left with
    # no text publishes nothing to judge.
    local prose
    prose=$(jq -c '.tool_input | del(.owner, .repo, .pullNumber, .expectedHeadSha, .merge_method)
      | select([.. | strings | select(test("\\S"))] | length > 0)' <<<"$payload" 2>/dev/null | tr -d '\r')
    [ -n "$prose" ] || exit 0
    printf '%s\n' "$prose" | section "$tool"
    return
  fi

  ran=$(jq -r '.tool_input.command // empty' <<<"$payload" 2>/dev/null)
  # cmd is for matching; the reviewer reads what runs.
  cmd=$(shell_cmd_plain "$tool" "$ran")
  [ "$tool" != Bash ] || cmd=$(shell_cmd_drop_heredocs <<<"$cmd")
  # Quoted text dropped, so a command that only mentions git push is not one.
  bare=$(sed -E "s/'[^']*'//g; s/\"[^\"]*\"//g" <<<"$cmd")
  local starts='(^|[;&|(]|&&|\|\|)[[:space:]]*([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*'
  local gitopts='([[:space:]]+-[^[:space:]]+([[:space:]]+[^[:space:]-][^[:space:]]*)?)*'
  # has_git_sub <sub>: the command runs git <sub> (commit, push).
  has_git_sub() { grep -qE "${starts}git${gitopts}[[:space:]]+$1([[:space:];&|)]|\$)" <<<"$bare"; }
  if has_git_sub commit; then
    kind=commit
  elif has_git_sub push; then
    kind=push
  elif grep -qE "${starts}gh[[:space:]]+(pr|issue|release|api)[[:space:]]" <<<"$bare" && ! gh_reads_only "$bare"; then
    kind=gh
  fi
  [ -n "$kind" ] || exit 0

  dir=$(grep -oE 'git[[:space:]]+-C[[:space:]]+[^[:space:];&|]+' <<<"$bare" | head -n 1 | awk '{print $3}')
  case "$dir" in "") dir=${cwd:-.} ;; /* | [A-Za-z]:[/\\]*) ;; *) dir="${cwd:-.}/$dir" ;; esac
  root=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)
  [ -n "$root" ] || [ "$kind" = gh ] || exit 0
  # Left to git when every commit and push in the command reaches git's hook
  # for it untouched; otherwise judged here, from the text. Options are read
  # with their quotes taken off, not dropped: '--no-verify' still skips hooks.
  # .gitconfig runs the hook from ~/bin, and does nothing where that is missing.
  local opts
  opts=$(tr -d "'\"" <<<"$cmd")
  if [ "$kind" != gh ] && [ -x "$HOME/bin/git_hook_claude_privacy.sh" ] && ! git_hooks_tampered "$opts"; then
    local judge_here="" sub event
    for sub in commit push; do
      has_git_sub "$sub" || continue
      event=commit-msg
      [ "$sub" = push ] && event=pre-push
      git_skips_hooks "$opts" "$sub" && judge_here=1
      git_config_hook_runs "$root" git_hook_claude_privacy.sh "$event" enabled || judge_here=1
    done
    [ -n "$judge_here" ] || exit 0
  fi
  [ -z "$root" ] || target=$(owner_repo "$(git -C "$root" remote get-url origin 2>/dev/null)")
  # gh names its repo per call. A quoted word with no space in it, as an API
  # path often is, is kept to be read; other quoted text is dropped.
  if [ "$kind" = gh ]; then
    target=$(gh_write_targets "$(sed -E "s/'([^'[:space:];&|]*)'/\\1/g; s/\"([^\"[:space:];&|]*)\"/\\1/g
      s/'[^']*'//g; s/\"[^\"]*\"//g" <<<"$cmd")" "$target")
  fi
  local public=""
  while read -r owner repo; do
    [ -n "$repo" ] && is_public "$owner" "$repo" && public=1 && break
  done <<<"$target"
  [ -n "$public" ] || exit 0

  printf '%s\n' "$ran" | section "command"
  case "$kind" in
    commit)
      # Against HEAD, not only the index: `git add x && git commit` arrives as
      # one command, before x is staged.
      git -C "$root" diff --no-color --no-ext-diff HEAD 2>/dev/null | grep '^[+@]' | section "change to commit"
      (cd "$root" && git ls-files -z --others --exclude-standard | xargs -0 -r head -c 20000 2>/dev/null) |
        section "untracked files"
      # A commit and a push in one command: the push carries what is already
      # committed, too.
      has_git_sub push || return 0
      (cd "$root" && commits_text HEAD --not --remotes) | section "commits to push"
      ;;
    push)
      (cd "$root" && commits_text HEAD --not --remotes) | section "commits to push"
      ;;
    gh)
      # The body a PR or issue reads from a file.
      while IFS= read -r f; do
        case "$f" in /* | [A-Za-z]:[/\\]*) ;; *) f="${cwd:-.}/$f" ;; esac
        # shellcheck disable=SC2094 # the name is only a heading; nothing writes $f
        if [ -f "$f" ]; then section "$(basename "$f")" <"$f"; fi
      done < <(grep -oE '(--body-file|-F)[[:space:]=]+[^[:space:];&|]+' <<<"$cmd" |
        sed -E 's/^(--body-file|-F)[[:space:]=]+//')
      ;;
  esac
}

payload=$(cat) || exit 0
# Every Bash call reaches this; leave before forking jq when it cannot matter.
# shellcheck source=bin/claude_shell_cmd.sh
. "${0%/*}/claude_shell_cmd.sh" || exit 1
# shellcheck source=bin/claude_privacy_lib.sh
. "${0%/*}/claude_privacy_lib.sh" || exit 1
shopt -s nocasematch
case "${payload//\`/}" in *git*commit* | *git*push* | *gh\ * | *gh.exe* | *mcp__*github*) ;; *) exit 0 ;; esac
shopt -u nocasematch
text=$(collect "$payload") || exit 0
privacy_verdict <<<"$text" && exit 0
"${0%/*}/claude_hook_report.sh" privacy_check private_text \
  "$(jq -r '.session_id // empty' <<<"$payload" 2>/dev/null | tr -d '\r')"
exit 2
