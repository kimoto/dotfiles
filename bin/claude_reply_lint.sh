#!/bin/bash
# Claude Code PreToolUse hook for messages that reach the owner in a claude.ai
# project thread (registered by settings-cloud.json): refuse a reply that
# writes a time in UTC or names an internal id outside a link, so the agent
# rewrites it before the owner reads it. A rule in a prompt or a memory note
# is followed only when it is remembered; this one holds every time.
#
# Times: the owner reads in their own zone, never UTC, so "06:08Z", "06:08 UTC",
# "UTC 06:08", GMT or an ISO stamp ending in +00:00 goes back to be rewritten.
# Ids: the prefixes below are the ones the project platform shows agents, and
# none means anything to a person: cmsg_ (a message), trig_ (a scheduled task),
# session_, chan_ (the project), toolu_ (a tool call). Inside a link target or
# a URL they are the link and pass.
#
# Prints nothing to allow; a deny JSON with the reason to refuse.
set -uo pipefail
# Bytes, not characters: in a UTF-8 locale kana count as word characters and
# "06:08Zに" would have no word boundary after the Z.
export LC_ALL=C

command -v jq >/dev/null 2>&1 || exit 0
payload=$(cat)

# The server's name can change on reconnect, so only the tool's own name counts.
case $(jq -r '.tool_name // empty' <<<"$payload" 2>/dev/null) in
  mcp__*__post_message | mcp__*__edit_message | mcp__*__request_decision) ;;
  *) exit 0 ;;
esac

# Every string the owner sees, whatever shape the card's options take; the
# message being edited and the attached files are addresses, not words.
text=$(jq -r '[.tool_input | del(.message_id, .attached_outputs) | .. | strings] | join("\n")' \
  <<<"$payload" 2>/dev/null) || exit 0
[ -n "$text" ] || exit 0

# Fenced blocks and code spans are quoted material (a log, a command), not the
# agent's words.
# shellcheck disable=SC2016 # the backticks are Markdown, not a command substitution
prose=$(awk '/^[[:space:]]*```/ { fenced = !fenced; next } !fenced' <<<"$text" | sed -E 's/`[^`]*`//g')

problems=()
time_re='[0-9]{1,2}:[0-9]{2}(:[0-9]{2})?(\.[0-9]+)?'
zone_re='(Z\b|[[:space:]]*\(?(UTC|GMT)\b|\+00:?00)'
if grep -qE "${time_re}${zone_re}|\b(UTC|GMT)[[:space:]]*${time_re}" <<<"$prose"; then
  problems+=("a time in UTC: write it in the owner's local time and drop the zone mark")
fi
ids=$(sed -E 's/\]\([^)]*\)/]()/g; s#https?://[^[:space:])>]+##g' <<<"$prose" \
  | grep -oE '\b(cmsg|trig|session|chan|toolu)_[A-Za-z0-9]{6,}' | head -3 | paste -sd ' ' -)
if [ -n "$ids" ]; then
  problems+=("an internal id ($ids): name the thing by its title, or put the id in a link target")
fi

[ ${#problems[@]} -gt 0 ] || exit 0
list=$(printf '%s; ' "${problems[@]}" | sed 's/; $//')
reason="This message reaches the owner as written. Rewrite it without $list, then send it again."
jq -cn --arg r "$reason" '{hookSpecificOutput: {hookEventName: "PreToolUse",
  permissionDecision: "deny", permissionDecisionReason: $r}}'
