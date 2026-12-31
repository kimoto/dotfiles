#!/bin/bash
# Claude Code Stop hook (cloud sessions): tells the owner's telemetry receiver
# what came of each call this session was stopped at, so whether a guard was
# right can be counted later. A container's transcript is gone once the
# session ends; on a machine that keeps them, bin/claude_block_outcomes.sh
# reads them any time and this hook is not needed.
#
# Sent: one block_outcome event per stop, with hook.block (a short hash of the
# call id), hook.guard, hook.why and hook.outcome, all words from the fixed
# lists of claude_block_outcomes.sh. An outcome can still change (the owner
# says yes an hour later), so it is sent again when it does: a reader keeps the
# newest event of each hook.block.
# ⚠️ Never holds a turn and changes no decision: it prints nothing, exits 0,
#    and does the reading in the background.
set -uo pipefail

# Nowhere to send means nothing to read.
[ -n "${TELEMETRY_INGEST_TOKEN:-}" ] && [ -n "${TELEMETRY_URL:-}" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0
payload=$(cat)
# A native jq.exe under Git Bash ends each line with CR LF.
session=$(jq -r '.session_id // empty' <<<"$payload" 2>/dev/null | tr -d '\r')
transcript=$(jq -r '.transcript_path // empty' <<<"$payload" 2>/dev/null | tr -d '\r')
# The id names a file below.
[[ $session =~ ^[A-Za-z0-9_-]{1,64}$ ]] && [ -r "$transcript" ] || exit 0

here=$(dirname "$(readlink -f "$0" 2>/dev/null || printf %s "$0")")
state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/claude-block-report"
# The stops already sent, one line each. Not local to report: its exit trap reads it.
sent="$state_dir/$session"

report() {
  # shellcheck source=bin/claude_telemetry_lib.sh
  . "$here/claude_telemetry_lib.sh"
  local files=("$transcript") f line _ block guard why outcome
  mkdir -p "$state_dir" || return 0
  # One reader per session: two turns ending together would send a stop twice.
  # A reader still going after 10 s is left to finish; the next turn sends what it missed. One from
  # 10 minutes ago was killed.
  [ -z "$(find "$sent.lock" -prune -mmin +10 2>/dev/null)" ] || rmdir "$sent.lock" 2>/dev/null
  local got=false
  for _ in $(seq 1 50); do
    mkdir "$sent.lock" 2>/dev/null && got=true && break
    sleep 0.2
  done
  $got || return 0
  trap 'rmdir "$sent.lock" 2>/dev/null' EXIT
  touch "$sent" || return 0
  # Subagents keep their own transcripts beside the session's.
  while IFS= read -r f; do files+=("$f"); done < <(find "${transcript%.jsonl}" -name '*.jsonl' -type f 2>/dev/null)
  while IFS= read -r line; do
    grep -qxF -- "$line" "$sent" && continue
    IFS=$'\t' read -r block guard why outcome <<<"$line"
    [ -n "$outcome" ] || continue
    telemetry_send block_outcome "$session" hook.block "$block" hook.guard "$guard" \
      hook.why "$why" hook.outcome "$outcome"
    # Kept only once the receiver took it, so the next turn tries again.
    wait "$!" || return 0
    # The newest outcome of a block is the last line that names it.
    { grep -v "^$block"$'\t' "$sent"; printf '%s\n' "$line"; } >"$sent.new" && mv "$sent.new" "$sent"
  done < <("$here/claude_block_outcomes.sh" --each -- "${files[@]}" 2>/dev/null)
}

(report) </dev/null >/dev/null 2>&1 &
exit 0
