#!/bin/bash
# Keeps a cloud session's transcript after its container is reclaimed: the
# container's files are gone within 30 days, and reading a conversation back
# from claude.ai costs a model's worth of tokens. The transcript is gzipped
# and encrypted with age to the owner's public key inside the container, so
# only ciphertext leaves it, then sent to the owner's telemetry receiver,
# which keeps one copy per transcript.
#
# Usage: claude_transcript_backup.sh [--final]   (hook JSON on stdin)
#   From the Stop hook: sends when the transcript changed since the last
#   good send and the last try was 5 minutes ago or more. --final
#   (SessionEnd) skips the 5 minutes and waits for a send still running.
#
# Returns at once: the work runs detached with every descriptor closed, so
# no turn waits on gzip, age or the network (latency.md: the transfer is the
# work, not a cost a person waits on).
#
# Sends only where the receiver is set up (TELEMETRY_INGEST_TOKEN, and
# OTEL_EXPORTER_OTLP_LOGS_ENDPOINT or TELEMETRY_URL) and the recipient file
# exists; elsewhere it does nothing.
# ⚠️ The token goes to curl on stdin, never in argv (security.md).
set -uo pipefail

# 5 minutes: close to live, as the owner asked, so a reclaimed container loses
# at most that much; still not per turn, which a busy session would turn into
# thousands of whole-transcript uploads a day. Each upload overwrites one key.
# A failed send waits as long, so a receiver that is down is not sent the
# whole transcript at every turn.
INTERVAL_S=${CLAUDE_TRANSCRIPT_BACKUP_INTERVAL_S:-300}
BASE_DIR=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
RECIPIENT_FILE=${CLAUDE_TRANSCRIPT_RECIPIENT_FILE:-$BASE_DIR/claudecode/transcript-recipient.txt}
STATE_DIR=${CLAUDE_TRANSCRIPT_STATE_DIR:-$HOME/.claude/transcript-backup}
PLAIN_ID_RE='^[A-Za-z0-9_-]{1,64}$'

# The receiver's base URL: the same one the OTel logs go to, without the path.
receiver=${OTEL_EXPORTER_OTLP_LOGS_ENDPOINT:-}
receiver=${receiver%/}
receiver=${receiver%/v1/logs}
[ -n "$receiver" ] || receiver=${TELEMETRY_URL:-}
receiver=${receiver%/}

# send_transcript <transcript> <key> <stamp> <mode>: runs detached. The stamp
# holds the last try's time and the size of the last good send.
send_transcript() {
  # tmp is global: the EXIT trap that removes it runs after this returns.
  local transcript=$1 key=$2 stamp=$3 mode=$4 size sum last_s good_size
  exec 9>"$stamp.lock"
  # At session end, wait for a Stop send still running: nothing comes after.
  # 600 s outlasts the longest send, 240 s encrypting and 300 s uploading.
  if [ "$mode" = --final ]; then flock -w 600 9 || exit 0; else flock -n 9 || exit 0; fi
  read -r last_s good_size 2>/dev/null <"$stamp" || good_size=-1
  size=$(stat -c %s "$transcript") || exit 1
  [ "$size" != "$good_size" ] || exit 0
  printf '%s %s\n' "$(date +%s)" "$good_size" >"$stamp"
  tmp=$(mktemp) || exit 1
  trap 'rm -f "$tmp"' EXIT
  # shellcheck disable=SC2016 # expanded by the inner shell, from its arguments
  timeout 240 bash -c 'gzip -c "$1" | age -R "$2" >"$3"' _ "$transcript" "$RECIPIENT_FILE" "$tmp" || exit 1
  sum=$(sha256sum "$tmp" | cut -d' ' -f1)
  # -T streams the file instead of reading it into memory.
  # --max-time 300: a slow upload of a large session must still end.
  printf 'header = "Authorization: Bearer %s"\n' "$TELEMETRY_INGEST_TOKEN" |
    curl -sSf -o /dev/null --max-time 300 -K - -T "$tmp" \
      -H "x-content-sha256: $sum" "$receiver/transcripts/$key" || exit 1
  # The receiver stores the bytes only when they match the sha256, so a 2xx
  # is what makes this size the last good one.
  printf '%s %s\n' "$(date +%s)" "$size" >"$stamp"
}

if [ "${1:-}" = --send ]; then
  send_transcript "$2" "$3" "$4" "$5"
  exit 0
fi

mode=${1:-}
input=$(cat)
[ -n "${TELEMETRY_INGEST_TOKEN:-}" ] && [[ $receiver == https://* ]] || exit 0
[ -s "$RECIPIENT_FILE" ] || exit 0
for c in jq gzip age curl flock sha256sum setsid timeout; do command -v "$c" >/dev/null 2>&1 || exit 0; done

transcript=$(jq -r '.transcript_path // empty' <<<"$input" 2>/dev/null)
session=$(jq -r '.session_id // empty' <<<"$input" 2>/dev/null)
[ -f "$transcript" ] && [[ $session =~ $PLAIN_ID_RE ]] || exit 0
# The cloud session's id ties the copy to its claude.ai conversation.
remote=${CLAUDE_CODE_REMOTE_SESSION_ID:-local}
[[ $remote =~ $PLAIN_ID_RE ]] || remote=local

mkdir -p "$STATE_DIR" || exit 0
stamp="$STATE_DIR/$session"
last_s=0 good_size=-1
read -r last_s good_size 2>/dev/null <"$stamp"
[ "$(stat -c %s "$transcript" 2>/dev/null)" != "$good_size" ] || exit 0
[ "$mode" = --final ] || [ $(( $(date +%s) - ${last_s:-0} )) -ge "$INTERVAL_S" ] || exit 0

setsid -f "$0" --send "$transcript" "$remote/$session" "$stamp" "$mode" </dev/null >/dev/null 2>&1
exit 0
