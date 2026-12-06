#!/usr/bin/env bats

# Tests for bin/claude_transcript_backup.sh: a transcript leaves only as age
# ciphertext that the owner's key turns back into the same bytes, with its
# sha256 named and the token only on stdin; it is sent again only once it
# changed and 5 minutes passed since the last try, and at session end
# without the wait, after a send still running.

# WORK, not TMP: Git Bash on Windows exports TMP=/tmp, and a teardown after an
# early skip would remove it.
setup() {
  for c in age flock setsid sha256sum pgrep; do
    command -v "$c" >/dev/null || skip "$c is not installed"
  done
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  BACKUP="$REPO_ROOT/bin/claude_transcript_backup.sh"
  WORK="$(mktemp -d)"
  # The real recipient is post-quantum (age1pq), which only age 1.3+ can make.
  age-keygen -pq -o "$WORK/key" 2>/dev/null || skip "age-keygen has no -pq (age < 1.3)"
  age-keygen -y "$WORK/key" >"$WORK/recipient"
  # A curl that keeps its argv, stdin and the uploaded file instead of sending.
  mkdir -p "$WORK/bin"
  cat >"$WORK/bin/curl" <<'SH'
#!/bin/bash
printf '%s\n' "$@" >"$SENT.args"
cat >"$SENT.stdin"
prev=
for a in "$@"; do [ "$prev" = -T ] && cp "$a" "$SENT.body"; prev=$a; done
exit "${CURL_EXIT:-0}"
SH
  chmod +x "$WORK/bin/curl"
  export PATH="$WORK/bin:$PATH" SENT="$WORK/sent"
  export TELEMETRY_INGEST_TOKEN=tok123 TELEMETRY_URL=https://receiver.example
  unset OTEL_EXPORTER_OTLP_LOGS_ENDPOINT
  export CLAUDE_TRANSCRIPT_RECIPIENT_FILE="$WORK/recipient"
  export CLAUDE_TRANSCRIPT_STATE_DIR="$WORK/state" CLAUDE_CODE_REMOTE_SESSION_ID=cse_1
  printf '{"type":"user","message":"hello"}\n' >"$WORK/t.jsonl"
  HOOK="{\"session_id\":\"abc-1\",\"transcript_path\":\"$WORK/t.jsonl\"}"
}

teardown() {
  [ -z "${WORK:-}" ] || rm -rf "$WORK"
}

wait_for_sends() {
  for _ in $(seq 100); do pgrep -f "$BACKUP --send" >/dev/null || return 0; sleep 0.05; done
}

# backup [--final]: run it as a hook would and wait for the detached send.
backup() {
  rm -f "$SENT".*
  run "$BACKUP" "$@" <<<"$HOOK"
  wait_for_sends
}

@test "the transcript leaves as ciphertext the owner's key restores, with its sha256 and the token on stdin" {
  backup
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  grep -qx 'https://receiver.example/transcripts/cse_1/abc-1' "$SENT.args"
  ! grep -q tok123 "$SENT.args"
  grep -q 'Authorization: Bearer tok123' "$SENT.stdin"
  ! grep -q hello "$SENT.body"
  grep -qx "x-content-sha256: $(sha256sum "$SENT.body" | cut -d' ' -f1)" "$SENT.args"
  age -d -i "$WORK/key" "$SENT.body" | gunzip | cmp - "$WORK/t.jsonl"
  # The ciphertext the upload read from is gone once the send is done.
  [ -z "$(find "${TMPDIR:-/tmp}" -maxdepth 1 -newer "$WORK/t.jsonl" -name 'tmp.*' -type f -size +0 2>/dev/null)" ]
}

@test "the receiver Claude Code's logs go to wins, and an odd cloud session id is sent as local" {
  export OTEL_EXPORTER_OTLP_LOGS_ENDPOINT=https://other.example/v1/logs/ CLAUDE_CODE_REMOTE_SESSION_ID='../x'
  backup
  grep -qx 'https://other.example/transcripts/local/abc-1' "$SENT.args"
}

@test "it is sent again only after it changed and 5 minutes passed, or at session end" {
  backup
  [ -e "$SENT.args" ]
  backup
  [ ! -e "$SENT.args" ]
  echo more >>"$WORK/t.jsonl"
  backup
  [ ! -e "$SENT.args" ]
  backup --final
  [ -e "$SENT.args" ]
  echo more >>"$WORK/t.jsonl"
  CLAUDE_TRANSCRIPT_BACKUP_INTERVAL_S=0 backup
  [ -e "$SENT.args" ]
  backup --final
  [ ! -e "$SENT.args" ]
}

@test "a failed send is tried again after the interval or at session end, not at every turn" {
  CURL_EXIT=22 backup
  [ -e "$SENT.args" ]
  backup
  [ ! -e "$SENT.args" ]
  CLAUDE_TRANSCRIPT_BACKUP_INTERVAL_S=0 backup
  [ -e "$SENT.args" ]
  echo more >>"$WORK/t.jsonl"
  CURL_EXIT=22 backup --final
  backup --final
  [ -e "$SENT.args" ]
}

@test "a send still running makes a Stop send skip, and the session-end send wait for it" {
  mkdir -p "$WORK/state"
  (exec 9>"$WORK/state/abc-1.lock"; flock 9; sleep 1) &
  sleep 0.2
  backup
  [ ! -e "$SENT.args" ]
  backup --final
  [ -e "$SENT.args" ]
}

@test "nothing is sent without a token, https, a recipient, a plain session id or a transcript" {
  bad_session="{\"session_id\":\"../x\",\"transcript_path\":\"$WORK/t.jsonl\"}"
  no_file="{\"session_id\":\"a\",\"transcript_path\":\"$WORK/none.jsonl\"}"
  for name in no-token http no-recipient session no-file; do
    rm -rf "$SENT".* "$WORK/state"
    case $name in
      no-token) TELEMETRY_INGEST_TOKEN="" run "$BACKUP" <<<"$HOOK" ;;
      http) TELEMETRY_URL=http://receiver.example run "$BACKUP" <<<"$HOOK" ;;
      no-recipient) CLAUDE_TRANSCRIPT_RECIPIENT_FILE=$WORK/none run "$BACKUP" <<<"$HOOK" ;;
      session) run "$BACKUP" <<<"$bad_session" ;;
      no-file) run "$BACKUP" <<<"$no_file" ;;
    esac
    [ "$status" -eq 0 ]
    wait_for_sends
    [ ! -e "$SENT.args" ]
  done
}

@test "the cloud settings run it at every Stop and, without the wait, at SessionEnd" {
  settings="$REPO_ROOT/claudecode/settings-cloud.json"
  jq -er '.hooks.Stop[].hooks[].command' "$settings" | grep -q 'claude_transcript_backup.sh"; exit 0'
  jq -er '.hooks.SessionEnd[].hooks[].command' "$settings" | grep -q 'claude_transcript_backup.sh" --final; exit 0'
}
