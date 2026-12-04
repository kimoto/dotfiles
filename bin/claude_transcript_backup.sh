#!/bin/bash
# Keeps a cloud session's transcript after its container is reclaimed: the
# container's files are gone within 30 days, and reading a conversation back
# from claude.ai costs a model's worth of tokens. The transcript is gzipped
# and encrypted with age to the owner's public key inside the container, so
# only ciphertext leaves it, then sent to the owner's telemetry receiver,
# which keeps it in object storage under one key per transcript.
#
# Usage: claude_transcript_backup.sh [--final]   (hook JSON on stdin)
#   From the Stop hook: sends when the transcript changed and the last send
#   was 30 minutes ago or more. --final (SessionEnd) skips the 30 minutes.
#
# Returns at once: the work runs detached with every descriptor closed, so
# no turn waits on gzip, age or the network (latency.md: the transfer is the
# work, not a cost a person waits on).
#
# Sends only where the receiver is set up (TELEMETRY_INGEST_TOKEN and
# TELEMETRY_URL) and the recipient file exists; elsewhere it does nothing.
# ⚠️ The token goes to curl on stdin, never in argv (security.md).
set -uo pipefail

# 30 minutes: a reclaimed container loses at most that much, and a long
# session uploads its whole transcript about 50 times a day, not per turn.
INTERVAL_S=${CLAUDE_TRANSCRIPT_BACKUP_INTERVAL_S:-1800}
BASE_DIR=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
RECIPIENT_FILE=${CLAUDE_TRANSCRIPT_RECIPIENT_FILE:-$BASE_DIR/claudecode/transcript-recipient.txt}
STATE_DIR=${CLAUDE_TRANSCRIPT_STATE_DIR:-$HOME/.claude/transcript-backup}
ID='^[A-Za-z0-9_-]{1,64}$'

if [ "${1:-}" = --send ]; then
  transcript=$2 key=$3 stamp=$4 size=$5
  exec 9>"$stamp.lock"
  flock -n 9 || exit 0
  tmp=$(mktemp) || exit 1
  trap 'rm -f "$tmp"' EXIT
  gzip -c "$transcript" | age -R "$RECIPIENT_FILE" >"$tmp" || exit 1
  sum=$(sha256sum "$tmp" | cut -d' ' -f1)
  # --max-time 300: a slow upload of a large session must still end.
  printf 'header = "Authorization: Bearer %s"\n' "$TELEMETRY_INGEST_TOKEN" |
    curl -sSf -o /dev/null --max-time 300 -K - -X PUT \
      -H "x-content-sha256: $sum" --data-binary "@$tmp" \
      "${TELEMETRY_URL%/}/transcripts/$key" || exit 1
  # Written only after the receiver confirmed the checksum, so a failed send
  # is retried at the next turn instead of waiting 30 minutes.
  printf '%s %s\n' "$(date +%s)" "$size" >"$stamp"
  exit 0
fi

final=${1:-}
input=$(cat)
[ -n "${TELEMETRY_INGEST_TOKEN:-}" ] && [[ ${TELEMETRY_URL:-} == https://* ]] || exit 0
[ -s "$RECIPIENT_FILE" ] || exit 0
for c in jq gzip age curl flock sha256sum setsid; do command -v "$c" >/dev/null 2>&1 || exit 0; done

transcript=$(jq -r '.transcript_path // empty' <<<"$input" 2>/dev/null)
session=$(jq -r '.session_id // empty' <<<"$input" 2>/dev/null)
[ -f "$transcript" ] && [[ $session =~ $ID ]] || exit 0
# The cloud session's id ties the object to its claude.ai conversation.
remote=${CLAUDE_CODE_REMOTE_SESSION_ID:-local}
[[ $remote =~ $ID ]] || remote=local

size=$(stat -c %s "$transcript" 2>/dev/null) || exit 0
mkdir -p "$STATE_DIR" || exit 0
stamp="$STATE_DIR/$session"
read -r last_s last_size 2>/dev/null <"$stamp" || { last_s=0 last_size=-1; }
[ "$size" != "$last_size" ] || exit 0
[ "$final" = --final ] || [ $(( $(date +%s) - ${last_s:-0} )) -ge "$INTERVAL_S" ] || exit 0

setsid -f "$0" --send "$transcript" "$remote/$session" "$stamp" "$size" </dev/null >/dev/null 2>&1
exit 0
