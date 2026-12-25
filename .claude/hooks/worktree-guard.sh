#!/bin/bash
# PreToolUse hook for Bash calls: refuse a worktree made from the shell and
# point the agent at the EnterWorktree tool instead. It only matches text, so
# settings.json caps it at 5s: anything slower is a hang, and it would hold up
# every Bash call.
#
# Bash resets its cwd to the project after every command, so a session that
# works in such a worktree through `cd <worktree> && ...` never actually moves:
# Claude, its tmux pane, and so prefix + v / V and bin/claude_tmux_hunk.sh all
# stay on the main checkout and show an empty diff. EnterWorktree moves Claude.
#
# Claude Code sends the tool call as JSON on stdin and reads hookSpecificOutput
# JSON back on stdout; printing nothing lets the call through. Quoted text is
# stripped before matching, so a command that only mentions one stays allowed.
# It reminds an agent that forgot; it is not a wall against one that hides it.
set -uo pipefail

command -v jq >/dev/null 2>&1 || exit 0

cmd=$(jq -r '.tool_input.command // empty' 2>/dev/null) || exit 0
[ -n "$cmd" ] || exit 0

# Quotes and here-documents may only span lines when every command in the call
# is one that stores or sends its text and never runs it. A list of what does
# run text is never complete; anything missing here only keeps the line-by-line
# reading at the end, which is too strict on messages, never too loose.
keeps_text='^((cat|echo|printf|tee|cd|ls|mkdir|true)'
keeps_text+='|git([[:space:]]+-C[[:space:]]+[^[:space:]]+)?[[:space:]]+(add|commit|status|log|diff|push)'
keeps_text+='|gh[[:space:]]+(pr|issue|api|release))([[:space:]<>]|$)'
# Shell syntax the reader below does not know.
unread_syntax='[<>]\(|\(\(|`|\$'"'"

# Prints the command without its quoted text and here-document bodies, and fails
# on whatever one level of quotes cannot settle. \047 is a single quote; "$(cat
# <<EOF" is the one nesting it knows, the usual way to pass a commit message.
# shellcheck disable=SC2016 # awk, not shell
plain_code='
function unsure() { failed = 1; exit 1 }
function here_doc(s) {
  if (doc != "" || s !~ /^<<-?[ \t]*["\047]?[A-Za-z_][A-Za-z_0-9]*["\047]?([ \t;&|>]|$)/) unsure()
  tabs = s ~ /^<<-/
  literal = s ~ /^<<-?[ \t]*["\047]/
  match(s, /[A-Za-z_][A-Za-z_0-9]*/)
  doc = substr(s, RSTART, RLENGTH)
}
doc != "" {
  if (tabs) sub(/^\t+/, "")
  if ($0 == doc) { doc = ""; closing = q != "" }
  else if (!literal && /\$\(|\\$/) unsure()
  next
}
length($0) > 20000 || (closing && !/^[ \t]*\)/) { unsure() }   # each quote copies the line
{
  closing = nested = 0
  rest = $0
  while (match(rest, q == "" ? "[\"\047\\\\#<]" : q == "\"" ? "[\"\\\\$]" : "\047")) {
    if (q == "") out = out substr(rest, 1, RSTART - 1)
    rest = substr(rest, RSTART)
    c = substr(rest, 1, 1)
    n = c == "\\" ? 2 : (q == "" && rest ~ /^<<</) ? 3 : (q == "" && rest ~ /^<</) ? 2 : 1
    if (rest == "\\" && doc != "") unsure()
    if (c == "$") {
      kept = "\"\""
      if (rest ~ /^\$\(cat <<[^ \t]+$/) { here_doc(substr(rest, 7)); nested = 1; n = length(rest) }
      else if (rest ~ /^\$\(/ || (rest ~ /^\$\{/ && rest !~ /^\$\{[^}"\047\\]*\}/)) unsure()
    } else if (c == q) { q = ""; out = out kept; kept = "" }
    else if (q == "" && (c == "\"" || c == "\047")) q = c
    else if (q == "") {
      if (c == "#" && rest ~ /["\047\\<]/) unsure()
      if (c == "<" && n == 2) here_doc(rest)
      out = out substr(rest, 1, n)
    }
    rest = substr(rest, n + 1)
  }
  if (q == "") { print out rest; out = "" }
  else {
    kept = "\"\""
    if (doc != "" && !nested) unsure()
  }
}
END { if (failed || q != "" || doc != "" || closing) exit 1 }'

# The first words of each command in the text on stdin, one command a line.
command_heads() {
  awk '{ while (sub(/\\$/, "") && (getline more) > 0) $0 = $0 more; print }' |
    sed -E 's/[0-9]*[<>]&[0-9-]+//g; s/&>/>/g' | tr ';&|()' '[\n*]' |
    sed -E 's/^[[:space:]]+//; /^(#|$)/d'
}

start='(^|[;&|(]|&&|\|\||\$\()[[:space:]]*'
# git (with any options, e.g. -C <dir>) worktree add, or the W helper's script.
git_add="${start}git([[:space:]]+-[^[:space:]]+([[:space:]]+[^[:space:]-][^[:space:]]*)?)*"
git_add+='[[:space:]]+worktree[[:space:]]+add([[:space:]]|$)'
helper="${start}([^[:space:]]*/)?worktree_new\.sh([[:space:]]|$)"
# Not through a pipe: grep -q leaves at the first match, and under pipefail the
# writer it cuts off would turn that match into a pass.
makes_worktree() { grep -qE "$git_add|$helper" <<<"$1"; }

[[ "$cmd" == *worktree* ]] || exit 0

deny=false
if ! [[ "$cmd" =~ $unread_syntax ]] && bare=$(printf '%s' "$cmd" | awk "$plain_code" 2>/dev/null); then
  if makes_worktree "$bare"; then
    deny=true
  elif heads=$(printf '%s\n' "$bare" | command_heads) && ! grep -qvE "$keeps_text" <<<"$heads"; then
    exit 0
  fi
fi
if ! $deny; then
  # A double-quoted string holding a $ stays: "$(worktree_new.sh ...)" runs it.
  bare=$(printf '%s' "$cmd" | sed -E "s/'[^']*'//g; s/\"[^\"\$]*\"//g")
  makes_worktree "$bare" || exit 0
fi

jq -cn '{
  hookSpecificOutput: {
    hookEventName: "PreToolUse",
    permissionDecision: "deny",
    permissionDecisionReason: ("Make the worktree with the EnterWorktree tool instead, then "
      + "`git switch -c <type>/<short-desc>` inside it; to work in one that already exists, "
      + "call EnterWorktree with its path. A worktree reached through `cd` in Bash leaves "
      + "this session on the main checkout, since Bash resets its directory after every "
      + "command, so the hunk diff beside it shows nothing.")
  }
}'
