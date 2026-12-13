#!/bin/bash
# Claude Code UserPromptSubmit hook: tells the owner's telemetry receiver
# whether this prompt is a person's turn, so outcomes can be counted per turn
# of the person's attention. Claude Code's own user_prompt event counts every
# prompt alike, and in a claude.ai project thread most prompts are wakes the
# platform sends (a relay from the coordinator, a PR event, a reminder).
#
# Sent: one prompt_origin event with hook.origin, one of
#   person  a wake whose triggering message a person wrote or tapped
#   wake    any other wake
#   direct  a prompt that is not a wake (typed in a plain session, or a routine's)
# and, for person, hook.turn: a short hash of the message id, so the same
# message seen by the coordinator and by the thread it starts counts once. A
# card tap carries no id and reaches one session only, so it goes without.
# ★The platform escapes `<` in message text, so a real wake holds exactly one
#  tag marked trigger="true". Any other count is no wake this hook can read,
#  and is counted as wake rather than guessed at.
# ⚠️ The prompt never leaves this script: only those fixed words and the hash.
# ⚠️ Runs on every prompt and never fails a turn — every path exits 0.
set -uo pipefail

command -v jq >/dev/null 2>&1 || exit 0
input=$(cat) || exit 0
session=$(jq -r '.session_id // empty' <<<"$input" 2>/dev/null) || exit 0
# One line, so a tag whose attributes wrap is still one match.
prompt=$(jq -r '.prompt // empty | gsub("\\s+"; " ")' <<<"$input" 2>/dev/null) || exit 0

origin=direct
extra=()
wake_tag='<wake[[:space:]>]'
if [[ $prompt =~ $wake_tag ]]; then
  origin=wake
  triggers=$(grep -oE '<message( [^>]*)? trigger="true"[^>]*>' <<<"$prompt")
  if [ "$(grep -c . <<<"$triggers")" -eq 1 ] &&
    [[ $triggers == *' from="human"'* && $triggers == *' trust="principal"'* ]]; then
    origin=person
    if [[ $triggers =~ \ id=\"([A-Za-z0-9_.-]+)\" ]]; then
      turn=$(printf '%s' "${BASH_REMATCH[1]}" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -c1-16)
      [ -z "$turn" ] || extra=(hook.turn "$turn")
    fi
  fi
fi

# shellcheck source=bin/claude_telemetry_lib.sh
. "${0%/*}/claude_telemetry_lib.sh"
telemetry_send prompt_origin "$session" hook.origin "$origin" ${extra[@]+"${extra[@]}"}
exit 0
