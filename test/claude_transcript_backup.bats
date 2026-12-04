#!/usr/bin/env bats

# Tests for bin/claude_transcript_backup.sh: a transcript leaves only as age
# ciphertext that the owner's key turns back into the same bytes, with its
# sha256 named and the token only on stdin; it is sent again only once it
# changed and 30 minutes passed (or at session end), and a failed send is
# retried at the next turn.

setup() {
  command -v age >/dev/null || skip "age is not installed"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  BACKUP="$REPO_ROOT/bin/claude_transcript_backup.sh"
  TMP="$(mktemp -d)"
  age-keygen -o "$TMP/key" 2>/dev/null
  age-keygen -y "$TMP/key" >"$TMP/recipient"
  # A curl that keeps its argv, stdin and the uploaded file instead of sending.
  mkdir -p "$TMP/bin"
  cat >"$TMP/bin/curl" <<'SH'
#!/bin/bash
printf '%s\n' "$@" >"$SENT.args"
cat >"$SENT.stdin"
for a in "$@"; do [[ $a == @* ]] && cp "${a#@}" "$SENT.body"; done
exit "${CURL_EXIT:-0}"
SH
  chmod +x "$TMP/bin/curl"
  export PATH="$TMP/bin:$PATH" SENT="$TMP/sent"
  export TELEMETRY_INGEST_TOKEN=tok123 TELEMETRY_URL=https://receiver.example
  export CLAUDE_TRANSCRIPT_RECIPIENT_FILE="$TMP/recipient"
  export CLAUDE_TRANSCRIPT_STATE_DIR="$TMP/state" CLAUDE_CODE_REMOTE_SESSION_ID=cse_1
  printf '{"type":"user","message":"hello"}\n' >"$TMP/t.jsonl"
}

teardown() {
  rm -rf "$TMP"
}

# backup [--final]: run it as a hook would and wait for the detached send.
backup() {
  rm -f "$SENT".*
  run "$BACKUP" "$@" <<<"{\"session_id\":\"abc-1\",\"transcript_path\":\"$TMP/t.jsonl\"}"
  for _ in $(seq 30); do
    [ -e "$SENT.args" ] && ! pgrep -f "$BACKUP --send" >/dev/null && break
    sleep 0.1
  done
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
  age -d -i "$TMP/key" "$SENT.body" | gunzip | cmp - "$TMP/t.jsonl"
}

@test "it is sent again only after it changed and 30 minutes passed, or at session end" {
  backup
  [ -e "$SENT.args" ]
  backup
  [ ! -e "$SENT.args" ]
  echo more >>"$TMP/t.jsonl"
  backup
  [ ! -e "$SENT.args" ]
  backup --final
  [ -e "$SENT.args" ]
  echo more >>"$TMP/t.jsonl"
  CLAUDE_TRANSCRIPT_BACKUP_INTERVAL_S=0 backup
  [ -e "$SENT.args" ]
  backup --final
  [ ! -e "$SENT.args" ]
}

@test "a failed send is tried again at the next turn" {
  CURL_EXIT=22 backup
  [ -e "$SENT.args" ]
  backup
  [ -e "$SENT.args" ]
}

@test "nothing is sent without a token, https, a recipient, or a plain session id" {
  hook="{\"session_id\":\"a\",\"transcript_path\":\"$TMP/t.jsonl\"}"
  for case in no-token http no-recipient session; do
    rm -rf "$SENT".* "$TMP/state"
    case $case in
      no-token) TELEMETRY_INGEST_TOKEN="" run "$BACKUP" <<<"$hook" ;;
      http) TELEMETRY_URL=http://receiver.example run "$BACKUP" <<<"$hook" ;;
      no-recipient) CLAUDE_TRANSCRIPT_RECIPIENT_FILE=$TMP/none run "$BACKUP" <<<"$hook" ;;
      session) run "$BACKUP" <<<"${hook/\"a\"/\"../x\"}" ;;
    esac
    [ "$status" -eq 0 ]
    sleep 0.3
    [ ! -e "$SENT.args" ]
  done
}
