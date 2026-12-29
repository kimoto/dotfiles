#!/bin/sh
# Claude Code PreToolUse hook (cloud sessions, matcher ^mcp__hearthbot__request_decision$):
# asks a thread once to think again before it puts up another decision card soon
# after its last one.
#
# Why: each card interrupts the owner, and cards that follow each other within
# minutes are often one question reworded, or several that fit on one card.
#
# ⚠️ Never a wall: the same call sent again goes through, so an urgent card or a
#    real follow-up costs one extra step and no wait.
# ⚠️ Fails open: a state file it cannot read or write lets the card through.
set -u

# 30 min: a card this soon after another is usually the same matter, still in the owner's head.
WINDOW_SECONDS="${CLAUDE_CARD_PACE_SECONDS:-1800}"
case "$WINDOW_SECONDS" in ''|*[!0-9]*) WINDOW_SECONDS=1800 ;; esac
# Sibling scripts sit next to the real file, not next to a link to it.
here=$(dirname "$(readlink -f "$0" 2>/dev/null || printf %s "$0")")

command -v jq >/dev/null 2>&1 || exit 0
session=$(jq -r 'select(.hook_event_name == "PreToolUse") | .session_id // empty' 2>/dev/null) || exit 0
# The id names a file below.
case "$session" in ''|*[!A-Za-z0-9_-]*) exit 0 ;; esac

dir="${XDG_STATE_HOME:-$HOME/.local/state}/claude-card-pace"
mkdir -p "$dir" 2>/dev/null || exit 0
state="$dir/$session"
now=$(date +%s)

# One line: when the last card went up, and "asked" once a stop has followed it.
last='' asked=''
[ ! -r "$state" ] || read -r last asked <"$state" || :
case "$last" in ''|*[!0-9]*) last=0 ;; esac

# A last card in the future means the clock moved: nothing to compare with.
if [ "$asked" = asked ] || [ "$last" -gt "$now" ] || [ "$((now - last))" -ge "$WINDOW_SECONDS" ]; then
  { printf '%s\n' "$now" >"$state"; } 2>/dev/null
  exit 0
fi
# Without the mark every retry would be stopped, so no mark means no stop.
{ printf '%s asked\n' "$last" >"$state"; } 2>/dev/null || exit 0

# In the background: a slow report must not run the hook past its timeout and lose the decision.
("$here/claude_hook_report.sh" card_pace second_card "$session" >/dev/null 2>&1 &)
reason=$(printf '%s' \
  "このスレッドは $(( (now - last) / 60 )) 分前にも決定カードを出している。出す前に1回だけ見直す: " \
  '(1) 前のカードの聞き直しなら、前のカードを close_decision で取り下げてから出す。' \
  '(2) この後も聞くことが分かっているなら、1枚にまとめる。' \
  '(3) 戻せることなら、聞かずに進めて後で報告する。守りや承認の決まりで聞く必要があるものは、省かず聞く。' \
  'それでも要るなら、同じ呼び出しをもう一度送れば通る。')
jq -cn --arg r "$reason" '{hookSpecificOutput: {hookEventName: "PreToolUse",
  permissionDecision: "deny", permissionDecisionReason: $r}}'
exit 0
