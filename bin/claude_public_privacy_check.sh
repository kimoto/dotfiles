#!/bin/bash
# Claude Code PreToolUse hook: the first time the agent runs a call that may
# publish to GitHub (a push, a PR, an issue, a comment, a release), stop it
# once and ask for the text to be read for the owner's private life by a
# reviewer in a fresh context. The same call again goes through.
#
# ★The agent gathers what it publishes and judges it; this hook only makes it
#  stop and look. A hook that worked out the target repo and the text from the
#  command line kept missing cases (a push and a PR in one line, a quoted
#  word read as a flag), and each fix grew it.
# ★Matches loosely: a miss is a forgotten look, an extra stop costs one retry.
#  Nor does it ask whether the repo is public — the agent knows, and skips the
#  review for a private one.
# ⚠️ Help against a slip, not a wall: an agent that wants past it just retries.
set -uo pipefail

command -v jq >/dev/null 2>&1 || exit 0
payload=$(cat)

# tr: a native jq.exe under Git Bash ends each line with CR LF.
{
  IFS= read -r session
  IFS= read -r tool
  IFS= read -r cmd
} < <(jq -r '(.session_id // ""), (.tool_name // ""),
  (.tool_input.command // "" | gsub("\n"; " "))' <<<"$payload" 2>/dev/null | tr -d '\r')

# may_publish: the call can write to GitHub. Commits stay local until a push,
# so the push is where the commits are read.
may_publish() {
  shopt -s nocasematch
  case $tool in
    mcp__*github*)
      [[ $tool =~ (create|update|add|push|merge|comment|review) ]]
      return
      ;;
    Bash | PowerShell) ;;
    *) return 1 ;;
  esac
  local start='(^|[^a-z0-9_.-])'
  local push="${start}git[[:space:]][^;&|]*push([[:space:]]|\$)"
  local verb='(create|comment|edit|review|close|reopen|upload)'
  local gh_write="${start}gh[[:space:]]+(pr|issue|release|gist)[[:space:]]+$verb"
  # gh api reads unless a method or a field says otherwise.
  local gh_api="${start}gh[[:space:]]+api[[:space:]]"
  local api_method='(-X|--method)[[:space:]=]*(post|patch|put|delete)'
  local api_field='[[:space:]](-f|-F|--field|--raw-field|--input)[[:space:]=]'
  [[ $cmd =~ $push || $cmd =~ $gh_write ]] && return 0
  [[ $cmd =~ $gh_api ]] && [[ $cmd =~ $api_method || $cmd =~ $api_field ]]
}

may_publish || exit 0

# One file per session and call: the retry of the same call passes, and a
# changed call (a body edited after the review) is stopped again.
dir="${XDG_STATE_HOME:-$HOME/.local/state}/claude-privacy-bump"
key=$(printf '%s\n%s\n%s' "$session" "$tool" "$cmd" | cksum | cut -d' ' -f1)
[ -f "$dir/$key" ] && exit 0
mkdir -p "$dir" && : >|"$dir/$key"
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
