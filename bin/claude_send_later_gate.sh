#!/bin/sh
# Claude Code PreToolUse hook (cloud sessions, matcher ^mcp__.*__send_later$): stops a
# check-in scheduled more than an hour ahead from a session whose context is
# already long, and points at a fresh session instead.
#
# Why: send_later wakes this same session. Past an hour its prompt cache has
# expired, so the wake writes the whole context into the cache again before it
# does anything — about $1 per 150K tokens on the current model, for a check
# that often makes three calls. A one-shot scheduled task that starts a new
# session with a prompt that stands alone (rules/closing.md) pays only the
# start-up of a session.
#
# ⚠️ Stops only a check-in the model marked its own (initiation own_followup or
#    own_initiative). One the person asked for, or one with no initiation,
#    passes: the person may want it in this thread.
# ⚠️ Fails open: a payload, time or transcript it cannot read lets the call
#    through, since a missed stop only costs money.
set -u

# 60 min: the cloud sessions' prompt cache lives an hour, so a wake inside it
# still reads the context cheaply. 150K: a project thread starts near 120K, so
# below this a fresh session saves little.
MAX_MINUTES="${CLAUDE_SEND_LATER_MAX_MINUTES:-60}"
MIN_TOKENS="${CLAUDE_SEND_LATER_MIN_TOKENS:-150000}"
# Sibling scripts sit next to the real file, not next to a link to it.
here=$(dirname "$(readlink -f "$0" 2>/dev/null || printf %s "$0")")

command -v jq >/dev/null 2>&1 || exit 0
payload=$(cat 2>/dev/null) || exit 0

fields=$(printf '%s' "$payload" | jq -r '[
  (.hook_event_name // ""), (.session_id // ""), (.transcript_path // ""),
  (.tool_input.initiation // ""), (.tool_input.delay_minutes // ""
    | if type == "number" then ceil else . end | tostring),
  (.tool_input.at // "")] | join("\u001f")' 2>/dev/null) || exit 0
set -f
old_ifs=$IFS
IFS=$(printf '\037')
# shellcheck disable=SC2086
set -- $fields
IFS=$old_ifs
set +f
event=${1:-} session=${2:-} transcript=${3:-} initiation=${4:-} delay=${5:-} at=${6:-}

[ "$event" = PreToolUse ] || exit 0
case "$initiation" in own_followup|own_initiative) ;; *) exit 0 ;; esac

# minutes_ahead: prints how far ahead the check-in fires, in whole minutes, or
# nothing when it cannot tell; part of a minute counts as a whole one. `at` is RFC 3339 or a local time with its zone in
# brackets (2026-04-20T09:00:00[Asia/Tokyo]). A zone date does not know, or a
# time with no zone or offset at all, would be read in this container's zone,
# so it counts as unreadable. A time already past prints zero or a negative
# number, which the caller's digits-only check lets through.
minutes_ahead() {
  case "$delay" in ''|*[!0-9]*) ;; *) printf '%s\n' "$delay"; return ;; esac
  [ -n "$at" ] || return
  case "$at" in
    *\[*\]) zone=${at##*[}; zone=${zone%]}
            case "$zone" in ''|*..*|/*) return ;; esac
            [ -f "/usr/share/zoneinfo/$zone" ] || return
            fire=$(TZ="$zone" date -d "$(printf '%s' "${at%%[*}" | tr T ' ')" +%s 2>/dev/null) ;;
    *[Zz]|*[+-][0-9][0-9]:[0-9][0-9]) fire=$(date -d "$at" +%s 2>/dev/null) ;;
    *) return ;;
  esac
  case "${fire:-}" in ''|*[!0-9]*) return ;; esac
  printf '%s\n' "$(( (fire - $(date +%s) + 59) / 60 ))"
}
minutes=$(minutes_ahead)
case "$minutes" in ''|*[!0-9]*) exit 0 ;; esac
[ "$minutes" -gt "$MAX_MINUTES" ] || exit 0

used=$("$here/claude_context_used.sh" "$transcript")
case "$used" in ''|*[!0-9]*) exit 0 ;; esac
[ "$used" -ge "$MIN_TOKENS" ] || exit 0

# In the background: a slow report must not run the hook past its timeout and lose the decision.
("$here/claude_hook_report.sh" send_later_gate cold_wake "$session" >/dev/null 2>&1 &)
reason=$(printf '%s' \
  "このセッションの文脈は $(( used / 1000 ))k トークンあり、${minutes} 分後に起こすとキャッシュが切れていて" \
  "文脈を丸ごと書き直す（1回 約\$1〜）。send_later ではなく、create_trigger の一回きり" \
  '（run_once_at・新しいセッション）に、それだけで分かる prompt を書いて置く。' \
  'create_trigger が使えない時は、coordinator に新しいスレッドを頼む。')
jq -cn --arg r "$reason" '{hookSpecificOutput: {hookEventName: "PreToolUse",
  permissionDecision: "deny", permissionDecisionReason: $r}}'
exit 0
