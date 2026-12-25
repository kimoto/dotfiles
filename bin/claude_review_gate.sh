#!/bin/bash
# Claude Code hook that has a PR's title and body, which no push carries,
# checked against the rules before the PR is opened (registered by
# bin/install_claude_review_gate.sh, and by settings-cloud.json in a
# container). It is optional help for the agent's own judgement; a check that
# must hold belongs in CI. Pushes pass: rules/git.md asks the agent to reread
# its own diff instead.
#
#   PreToolUse (gh pr create, or a GitHub MCP create_pull_request): the first
#     create on a branch is denied once. A later create whose HEAD builds on
#     the one asked about goes through; a branch reset or rebased away, or a
#     name reused once the work reached the default branch, is asked again.
set -uo pipefail

# The branches whose PR text was asked for.
pr_dir="${XDG_STATE_HOME:-$HOME/.local/state}/claude-review-pr"

# One file per repo and branch: two repos each have a main. cksum is POSIX, so
# a bare container has it where shasum may be missing. Sets REPLY.
repo_key_to() {
  local sum
  sum=$(cksum < <(printf '%s' "$1"))
  REPLY="${2//\//%}@${sum%% *}"
}

# default_ref <dir>: the remote's default branch, or nothing when the clone
# does not know it.
default_ref() {
  git -C "$1" symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null ||
    git -C "$1" rev-parse -q --symbolic-full-name --verify refs/remotes/origin/main 2>/dev/null
}

# builds_on <dir> <old> <new>: new is old with commits on top, or old amended.
# An amend keeps the parent and the author date; a reset and a fresh commit
# share only the parent, so the date tells them apart. Never true once old is
# on the remote's default branch: that line is finished.
builds_on() {
  [ -n "$2" ] && [ -n "$3" ] || return 1
  local def a b
  def=$(default_ref "$1")
  [ -n "$def" ] && git -C "$1" merge-base --is-ancestor "$2" "$def" 2>/dev/null && return 1
  git -C "$1" merge-base --is-ancestor "$2" "$3" 2>/dev/null && return 0
  a=$(git -C "$1" log -1 --format='%P %ad' --date=raw "$2" 2>/dev/null) || return 1
  b=$(git -C "$1" log -1 --format='%P %ad' --date=raw "$3" 2>/dev/null) || return 1
  [ -n "$a" ] && [ "$a" = "$b" ]
}

command -v jq >/dev/null 2>&1 || exit 0
payload=$(cat)

# Every Bash call passes through here; leave fast unless it can be a PR create.
# shellcheck source=bin/claude_shell_cmd.sh
. "${0%/*}/claude_shell_cmd.sh" || exit 1
shell_cmd_squeeze "$payload"
shopt -s nocasematch
case "$REPLY" in
  *create_pull_request* | *pr*create*) ;;
  *) exit 0 ;;
esac
shopt -u nocasematch

# A native jq.exe under Git Bash ends each line with CR LF, and the CR would
# stay on every field; it is taken out of each, as tr -d would.
{
  IFS= read -r event
  IFS= read -r session
  IFS= read -r cwd
  IFS= read -r tool
  IFS= read -r head
  IFS= read -r gh_repo
  IFS= read -r cmd
} < <(jq -r '(.hook_event_name // ""), (.session_id // ""), (.cwd // ""), (.tool_name // ""),
  (.tool_input.head // ""), ((.tool_input.owner // "") + "/" + (.tool_input.repo // "")),
  (.tool_input.command // "" | gsub("\n"; "\u001f"))' <<<"$payload" 2>/dev/null)
cr=$'\r'
event=${event//"$cr"/} session=${session//"$cr"/} cwd=${cwd//"$cr"/} tool=${tool//"$cr"/}
head=${head//"$cr"/} gh_repo=${gh_repo//"$cr"/} cmd=${cmd//"$cr"/}

[ "$event" = PreToolUse ] || exit 0

# deny <reason> <why>: why is a fixed word for telemetry, so the stops can be
# counted by kind without keeping the reason's text.
deny() {
  "${0%/*}/claude_hook_report.sh" review_gate "$2" "$session"
  jq -cn --arg r "$1" '{hookSpecificOutput: {hookEventName: "PreToolUse",
    permissionDecision: "deny", permissionDecisionReason: $r}}'
  exit 0
}

# What to check lives in the review-branch skill, which a person can also call
# by hand. A machine that pulled but has not re-linked reads the repo's copy.
skill_ref() {
  local f="$HOME/.claude/skills/review-branch/SKILL.md"
  [ -f "$f" ] || f="$(cd -P "$(dirname "$0")" && cd .. && pwd)/claudecode/skills/review-branch/SKILL.md"
  printf 'the review-branch skill (%s)' "$f"
}

# Lines come through jq as \x1f, as read takes one line per field.
cmd=${cmd//$'\x1f'/$'\n'}
shell_cmd_read_to "$tool" "$cmd"
cmd=$REPLY
starts='(^|[;&|(]|&&|\|\|)[[:space:]]*([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*'

# Which branch the PR is for: the MCP tool says it; gh takes --head/-H, or
# else the branch the session's checkout is on. The ask is kept per repo and
# branch with the tip it saw, so a branch name used again later for other work
# is asked again.
dir=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null || printf '<the repo dir>')
if [[ "$tool" == *__create_pull_request ]]; then
  where=$gh_repo tip=""
else
  shell_cmd_printf_grep_q "${starts}gh[[:space:]]+pr[[:space:]]+create([[:space:];&|)]|\$)" "$cmd" || exit 0
  # The first --head or -H, read in bash as grep -o | head -1 | sed would.
  head_re='(--head|-H)[= ]+[^[:space:]]+' head_opt='^(--head|-H)[= ]+'
  if [[ $cmd != *"$SHELL_CMD_NL"* ]] && shell_cmd_ascii "$cmd"; then
    head=""
    if [[ $cmd =~ $head_re ]]; then
      head=${BASH_REMATCH[0]}
      [[ $head =~ $head_opt ]] && head=${head:${#BASH_REMATCH[0]}}
    fi
  else
    head=$(printf '%s' "$cmd" | grep -oE "$head_re" | head -1 | sed -E "s/$head_opt//")
  fi
  [ -n "$head" ] || head=$(git -C "$cwd" symbolic-ref --short -q HEAD 2>/dev/null)
  where=$dir tip=$(git -C "$cwd" rev-parse -q --verify "refs/heads/$head" 2>/dev/null)
fi
[ -n "$head" ] || exit 0
repo_key_to "$where" "$head"
asked="$pr_dir/$REPLY"
if [ -f "$asked" ]; then
  seen=$(cat "$asked")
  [ -z "$tip" ] || [ -z "$seen" ] && exit 0
  if builds_on "$dir" "$seen" "$tip"; then
    printf '%s\n' "$tip" >"$asked"
    exit 0
  fi
fi
mkdir -p "$pr_dir" && printf '%s\n' "$tip" >"$asked"
# Asks nobody will build on again would otherwise pile up forever.
find "$pr_dir" -type f -mtime +30 -delete 2>/dev/null
deny "Before opening the PR for $head in $dir, check the title and body you are about to use as $(skill_ref) says under PR の題と本文, then create the PR again." pr_text
