#!/bin/bash
# Claude Code PreToolUse hook for messages that reach the owner in a claude.ai
# project thread (registered by settings-cloud.json): refuse a reply that
# writes a time in UTC or names an internal id outside a link, so the agent
# rewrites it before the owner reads it. A rule in a prompt or a memory note
# is followed only when it is remembered; this one holds every time.
#
# Times: the owner reads in their own zone, never UTC, so "06:08Z", "06:08 UTC"
# or an ISO stamp ending in Z or +00:00 goes back to be rewritten.
# Ids: cmsg_/trig_/session_/chan_/toolu_ mean nothing to a person; inside a
# Markdown link target, "[title](#cmsg_…)", they are the link and pass.
#
# Prints nothing to allow; a deny JSON with the reason to refuse.
set -uo pipefail

command -v jq >/dev/null 2>&1 || exit 0
payload=$(cat)

case $(jq -r '.tool_name // empty' <<<"$payload" 2>/dev/null) in
  mcp__hearthbot__post_message | mcp__hearthbot__edit_message | mcp__hearthbot__request_decision) ;;
  *) exit 0 ;;
esac

# Every string the owner sees: text, question, reason, option labels and lines.
text=$(jq -r '.tool_input | [.text, .question, .reason, (.options // [] | .[] | .label, .consequence)]
  | map(select(type == "string")) | join("\n")' <<<"$payload" 2>/dev/null) || exit 0
[ -n "$text" ] || exit 0

# Code spans are quoted material (a log line, a command), not the agent's words.
# shellcheck disable=SC2016 # the backticks are Markdown, not a command substitution
prose=$(printf '%s' "$text" | sed -E 's/`[^`]*`//g')

problems=()
if printf '%s' "$prose" | grep -qE '[0-9]{1,2}:[0-9]{2}(:[0-9]{2})?(\.[0-9]+)?(Z\b|[[:space:]]*UTC|\+00:?00)'; then
  problems+=("a time in UTC: write it in the owner's local time and drop the zone mark")
fi
ids=$(printf '%s' "$prose" | sed -E 's/\]\([^)]*\)/]()/g' \
  | grep -oE '\b(cmsg|trig|session|chan|toolu)_[A-Za-z0-9]{6,}' | head -3 | paste -sd ' ' -)
if [ -n "$ids" ]; then
  problems+=("an internal id ($ids): name the thing by its title, or put the id in a link target")
fi

[ ${#problems[@]} -gt 0 ] || exit 0
list=$(printf '%s; ' "${problems[@]}" | sed 's/; $//')
reason="This message reaches the owner as written. Rewrite it without $list, then send it again."
jq -cn --arg r "$reason" '{hookSpecificOutput: {hookEventName: "PreToolUse",
  permissionDecision: "deny", permissionDecisionReason: $r}}'
