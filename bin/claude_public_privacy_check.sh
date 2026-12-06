#!/bin/bash
# Claude Code PreToolUse hook: the first time the agent runs a call that may
# publish to GitHub (a push, a PR, an issue, a comment, a release), stop it
# once and ask for the text to be read for the owner's private life by a
# reviewer in a fresh context. The same call again goes through.
#
# ★The agent gathers what it publishes and judges it, so this hook never
#  works out the target repo or the text; it only makes the agent stop and
#  look. Nor does it ask whether the repo is public — the agent knows, and
#  skips the review for a private one.
# ★Matches loosely: a miss is a forgotten look, an extra stop costs one retry.
# ⚠️ Help against a slip, not a wall. Not seen: a push inside a script the
#    agent runs, a body file edited between the stop and the retry, new
#    commits in a repo other than the session's (git -C, cd), curl to the
#    API. An agent that wants past it just retries.
# ⚠️ Fails open — no jq, no place to record the stop: a guard that blocks
#    every push on a machine where it cannot run gets removed.
set -uo pipefail

command -v jq >/dev/null 2>&1 || exit 0
payload=$(cat)

# Every Bash call passes through here; leave before jq unless it can be a
# push, a gh call or a GitHub tool.
shopt -s nocasematch
case "${payload//\`/}" in
  *push* | *gh* | *github*) ;;
  *) exit 0 ;;
esac
shopt -u nocasematch

# tr: a native jq.exe under Git Bash ends each line with CR LF.
{
  IFS= read -r session
  IFS= read -r tool
  IFS= read -r cwd
  IFS= read -r input
  IFS= read -r cmd
} < <(jq -r '(.session_id // ""), (.tool_name // ""), (.cwd // ""), (.tool_input // {} | tojson),
  (.tool_input.command // "" | gsub("\n"; " "))' <<<"$payload" 2>/dev/null | tr -d '\r')

# may_publish: the call can write to GitHub. Commits stay local until a push,
# so the push is where the commits are read.
may_publish() {
  shopt -s nocasematch
  case $tool in
    # Every GitHub MCP tool but a read: a new write tool is stopped too.
    mcp__*github*)
      [[ ${tool##*__} =~ ^(get|list|search)_|(^|_)read$ ]] && return 1
      return 0
      ;;
    Bash | PowerShell) ;;
    *) return 1 ;;
  esac
  # shellcheck source=bin/claude_shell_cmd.sh
  . "${0%/*}/claude_shell_cmd.sh" || { echo "privacy check: cannot read claude_shell_cmd.sh" >&2; return 1; }
  local c start='(^|[^a-z0-9_.-])' end='([^a-z0-9_-]|$)'
  c=$(shell_cmd_plain "$tool" "$cmd")
  local push="${start}git[[:space:]][^;&|]*push$end"
  # Any gh call that names a writing verb, wherever its flags put it.
  local verb='(create|comment|edit|review|close|reopen|upload|merge|delete|fork|rename|archive|transfer|sync)'
  local gh_write="${start}gh[[:space:]][^;&|]*[[:space:]]$verb$end"
  # gh api reads unless a method or a field in the same call says otherwise.
  local gh_api="${start}gh[[:space:]][^;&|]*api[[:space:]][^;&|]*"
  local api_method='(-X|--method)[[:space:]=]*(post|patch|put|delete)'
  local api_field='[[:space:]](-f|-F|--field|--raw-field|--input)'
  [[ $c =~ $push || $c =~ $gh_write ]] && return 0
  [[ $c =~ $gh_api ]] || return 1
  local api=${BASH_REMATCH[0]}
  [[ $api =~ $api_method || $api =~ $api_field ]]
}

may_publish || exit 0

# One file per session, call and the tips of the session repo's branches: the
# retry of the same call passes; a changed body, or a push after new commits
# on any branch, is stopped again. A shell call is its command alone: the
# description beside it may be reworded on the retry.
case $tool in Bash | PowerShell) input=$cmd ;; esac
heads=$(git -C "${cwd:-.}" for-each-ref --format='%(objectname)' refs/heads 2>/dev/null)
dir="${XDG_STATE_HOME:-${HOME:-}/.local/state}/claude-privacy-bump"
key=$(printf '%s\n%s\n%s\n%s' "$session" "$tool" "$input" "$heads" | cksum | cut -d' ' -f1)
[ -f "$dir/$key" ] && exit 0
{ mkdir -p "$dir" && : >|"$dir/$key"; } 2>/dev/null || exit 0
# A day is longer than any retry; older files are never read again.
find "$dir" -type f -mtime +1 -delete 2>/dev/null

"${0%/*}/claude_hook_report.sh" privacy_bump publish "$session"
jq -cn --arg r "Stopped once: this call may publish to GitHub. If the target repo is private, \
run the same call again. If it is public, first hand exactly what it publishes — the commit \
messages and diff of the range a push sends, or the title and body of a PR, issue or comment — \
to a fresh subagent (Agent tool, model sonnet, not a fork) and ask whether any of it reveals the \
owner's private life: employer, home, health, family, hours, or a repo a stranger cannot open. \
Fix what it finds, then run the call again." \
  '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
