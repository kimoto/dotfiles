#!/bin/bash
# Claude Code PreToolUse hook for messages that reach the owner in a claude.ai
# project thread (registered by settings-cloud.json): refuse a reply that
# writes a time in UTC or names an internal id outside a link, so the agent
# rewrites it before the owner reads it. A rule in a prompt or a memory note
# is followed only when it is remembered; this one holds every time.
#
# Prints nothing to allow; a deny JSON with the reason to refuse. Without jq,
# or on input it cannot read, it allows: it corrects wording, it guards nothing.
set -uo pipefail
# Bytes, not characters: in a UTF-8 locale kana count as word characters and
# "06:08Zに" would have no word boundary after the Z.
export LC_ALL=C

command -v jq >/dev/null 2>&1 || exit 0
payload=$(cat)

# The server's name can change on reconnect, so only the tool's own name counts.
case $(jq -r '.tool_name // empty' <<<"$payload" 2>/dev/null) in
  mcp__*__post_message | mcp__*__edit_message | mcp__*__request_decision | mcp__*__ask_decision) ;;
  *) exit 0 ;;
esac

# Only the fields the owner reads; ids in addressing fields are the tool's own.
text=$(jq -r '.tool_input | [.text, .question, .reason,
    (.options // [] | if type == "array" then .[] else . end
      | if type == "object" then .label, .consequence, .description else . end)]
  | map(strings) | join("\n")' <<<"$payload" 2>/dev/null) || exit 0
[ -n "$text" ] || exit 0

# Fenced blocks and code spans are quoted material (a log, a command), not the
# agent's words. A fence left open quotes nothing: its lines are checked.
# shellcheck disable=SC2016 # the backticks are Markdown, not a command substitution
prose=$(awk '
  /^[[:space:]]*```+[^`]*$/ { if (fenced) { fenced = 0; held = "" } else fenced = 1; next }
  fenced { held = held $0 "\n"; next }
  { print }
  END { if (fenced) printf "%s", held }' <<<"$text" | sed -E 's/`[^`]*`//g')

problems=()

# "06:08Z", "06:08 UTC", "(GMT)", "+00:00" after a time, or "UTC 06:08" before
# one; "GMT+9" and "UTC+09:00" name a local zone and pass, "UTC+0" does not. The zone words
# take any case; Z only as a capital, so "3:45 z-score" passes.
clock='[0-9]{1,2}:[0-9]{2}(:[0-9]{2})?(\.[0-9]+)?'
zone_word='([Uu][Tt][Cc]|[Gg][Mm][Tt])'
utc_word="${zone_word}\\)?([^+A-Za-z0-9-]|\$|[+-]0+(:?0+)?([^0-9:]|\$))"
after_clock="${clock}([[:space:]]?Z\b|[[:space:]]*\(?${utc_word}|[[:space:]]*\+00:?00)"
before_clock="\\b${zone_word}[[:space:]]*${clock}"
if grep -qE "${after_clock}|${before_clock}" <<<"$prose"; then
  problems+=("a time in UTC: write it in the owner's local time and drop the zone mark")
fi

# The project platform's ids: a prefix, then "01" and a run of base-62 (every
# one seen so far, of each prefix, starts 01). The
# prefixes are the ones it shows agents: cmsg_ (a message), trig_ (a scheduled
# task), session_, chan_ (the project), toolu_ (a tool call). Words such as
# session_cookie do not start with 01 and pass.
id_re='\b(cmsg|trig|session|chan|toolu)_01[A-Za-z0-9]{6,}'
url_chars="[A-Za-z0-9._~:/?#@!\$&'*+,;=%-]"
outside_links=$(sed -E "s/\]\([^)]*\)/]()/g; s|https?://${url_chars}+||g" <<<"$prose")
ids=$(grep -oE "$id_re" <<<"$outside_links" | head -3 | paste -sd ' ' -)
if [ -n "$ids" ]; then
  problems+=("an internal id ($ids): name the thing by its title, put the id in a link target, or quote it as code")
fi

[ ${#problems[@]} -gt 0 ] || exit 0
list=$(printf '%s; ' "${problems[@]}" | sed 's/; $//')
reason="This message reaches the owner as written. Rewrite it without $list, then send it again."
jq -cn --arg r "$reason" '{hookSpecificOutput: {hookEventName: "PreToolUse",
  permissionDecision: "deny", permissionDecisionReason: $r}}'
