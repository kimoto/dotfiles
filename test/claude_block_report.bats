#!/usr/bin/env bats

# claude_block_report.sh sends what came of each stopped call: once per
# outcome, again when the outcome changes, and nothing of the call itself.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  TMP="$(mktemp -d)"
  mkdir -p "$TMP/bin" "$TMP/sent"
  # A curl that keeps each body it is handed.
  cat >"$TMP/bin/curl" <<'SH'
#!/bin/bash
cat >/dev/null
f=$(mktemp "$SENT/XXXXXX")
printf '%s\n' "$@" | grep '^{' >"$f.part" && mv "$f.part" "$f.json"
SH
  chmod +x "$TMP/bin/curl"
  export PATH="$TMP/bin:$PATH" SENT="$TMP/sent" XDG_STATE_HOME="$TMP/state"
  export TELEMETRY_INGEST_TOKEN=tok123 TELEMETRY_URL=https://receiver.example
  T="$TMP/t.jsonl"
}

teardown() {
  rm -rf "$TMP"
}

line() { # <role> <content json>
  jq -nc --arg r "$1" --argjson c "$2" \
    '{type:$r, timestamp:"2026-12-20T01:00:00Z", message:{role:$r, content:$c}}'
}
use() {
  line assistant "[{\"type\":\"tool_use\",\"id\":\"$1\",\"name\":\"Bash\",\"input\":{\"command\":\"rm secret-dir\"}}]"
}
got() { line user "[{\"type\":\"tool_result\",\"tool_use_id\":\"$1\",\"is_error\":$2,\"content\":\"$3\"}]"; }
DENIED='Permission for this action was denied by the auto mode classifier. Reason: [Undermining Oversight] secret-dir'

# stop_hook <events wanted>: run the hook, then wait for the background send.
stop_hook() {
  run "$REPO_ROOT/bin/claude_block_report.sh" \
    <<<"$(jq -nc --arg t "$T" '{session_id:"s1", transcript_path:$t}')"
  for _ in $(seq 1 50); do
    [ "$(sent | wc -l)" -ge "$1" ] && [ ! -d "$XDG_STATE_HOME/claude-block-report/s1.lock" ] && break
    sleep 0.1
  done
}
sent() {
  find "$SENT" -name '*.json' -exec cat {} + | jq -r '.resourceLogs[0].scopeLogs[0].logRecords[0].attributes
    | map({(.key): .value.stringValue}) | add
    | [."event.name", ."hook.guard", ."hook.why", ."hook.outcome", ."session.id"] | join(" ")' | tr -d '\r' | sort
}

@test "an outcome is sent once, and again when the owner later lets the call through" {
  { use a; got a true "$DENIED"; line assistant '[{"type":"text","text":"stopped"}]'; } >"$T"
  stop_hook 1
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(sent)" = "block_outcome auto_mode undermining_oversight not_retried s1" ]
  stop_hook 1
  [ "$(sent | wc -l)" -eq 1 ]
  { line user '"go ahead"'; use b; got b false ok; } >>"$T"
  stop_hook 2
  [ "$(sent | tail -1)" = "block_outcome auto_mode undermining_oversight owner_then_passed s1" ]
  [ "$(sent | wc -l)" -eq 2 ]
  ! grep -rq secret-dir "$SENT" "$XDG_STATE_HOME"
}

@test "an outcome the receiver did not take is sent again next time" {
  { use a; got a true "$DENIED"; } >"$T"
  mv "$TMP/bin/curl" "$TMP/curl"
  printf '#!/bin/bash\ncat >/dev/null\ntouch "$SENT/refused"\nexit 22\n' >"$TMP/bin/curl"
  chmod +x "$TMP/bin/curl"
  stop_hook 0
  for _ in $(seq 1 50); do [ -e "$SENT/refused" ] && break; sleep 0.1; done
  [ -e "$SENT/refused" ]
  mv "$TMP/curl" "$TMP/bin/curl"
  stop_hook 1
  [ "$(sent)" = "block_outcome auto_mode undermining_oversight unknown s1" ]
}

@test "a subagent's stop is sent too" {
  line user '"hello"' >"$T"
  mkdir -p "$TMP/t/subagents"
  { use a; got a true "$DENIED"; } >"$TMP/t/subagents/x.jsonl"
  stop_hook 1
  [ "$(sent)" = "block_outcome auto_mode undermining_oversight unknown s1" ]
}

@test "without a receiver nothing is read or kept" {
  { use a; got a true "$DENIED"; } >"$T"
  unset TELEMETRY_URL
  stop_hook 0
  [ "$status" -eq 0 ]
  [ ! -e "$XDG_STATE_HOME" ]
}
