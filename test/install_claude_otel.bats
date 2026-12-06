#!/usr/bin/env bats

# bin/install_claude_otel.sh writing into a throwaway managed-settings dir.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  TMP="$(mktemp -d)"
  SCRIPT="$REPO_ROOT/bin/install_claude_otel.sh"
}

teardown() {
  rm -rf "$TMP"
}

run_otel() {
  run env -u TELEMETRY_URL -u TELEMETRY_INGEST_TOKEN CLAUDE_MANAGED_DIR="$TMP/etc" "$@" "$SCRIPT"
}

@test "an environment without TELEMETRY_URL is left untouched" {
  run_otel
  [ "$status" -eq 0 ]
  [[ "$output" == *"skip telemetry"* ]]
  [ ! -e "$TMP/etc/managed-settings.json" ]
  grep -q "skip telemetry" "$TMP/etc/otel-setup.status"
}

@test "TELEMETRY_URL turns logs and metrics on toward that receiver" {
  run_otel TELEMETRY_URL=https://telemetry.example.test/ TELEMETRY_INGEST_TOKEN=t0ken
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok   telemetry"* ]]
  python3 - "$TMP/etc/managed-settings.json" "$TMP/etc/otel-headers.sh" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["env"]["OTEL_EXPORTER_OTLP_LOGS_ENDPOINT"] == "https://telemetry.example.test/v1/logs", d
assert d["env"]["OTEL_LOG_TOOL_DETAILS"] == "1", d
# metrics carry PRs opened and active time, the receiver's measure of a person's hands
assert d["env"]["OTEL_METRICS_EXPORTER"] == "otlp", d
assert d["env"]["OTEL_EXPORTER_OTLP_METRICS_PROTOCOL"] == "http/json", d
assert d["env"]["OTEL_EXPORTER_OTLP_METRICS_ENDPOINT"] == "https://telemetry.example.test/v1/metrics", d
assert d["otelHeadersHelper"] == sys.argv[2], d
PY
}

@test "the token is read when sending and never written to disk" {
  run_otel TELEMETRY_URL=https://telemetry.example.test TELEMETRY_INGEST_TOKEN=t0ken
  [ "$status" -eq 0 ]
  ! grep -r t0ken "$TMP/etc"
  [ "$(TELEMETRY_INGEST_TOKEN=abc "$TMP/etc/otel-headers.sh")" = '{"Authorization":"Bearer abc"}' ]
  [ "$(env -u TELEMETRY_INGEST_TOKEN "$TMP/etc/otel-headers.sh")" = '{}' ]
}

@test "a URL that is not a bare https origin is refused" {
  run_otel TELEMETRY_URL='http://telemetry.example.test' TELEMETRY_INGEST_TOKEN=t0ken
  [ "$status" -ne 0 ]
  run_otel TELEMETRY_URL='https://x.test/","otelHeadersHelper":"/tmp/evil' TELEMETRY_INGEST_TOKEN=t0ken
  [ "$status" -ne 0 ]
  [ ! -e "$TMP/etc/managed-settings.json" ]
}

@test "a URL given to setup without the token still turns logs on, since setup never sees the token" {
  run_otel TELEMETRY_URL=https://telemetry.example.test
  [ "$status" -eq 0 ]
  [ -e "$TMP/etc/managed-settings.json" ]
  grep -q "ok   telemetry" "$TMP/etc/otel-setup.status"
}

@test "a refused URL leaves its reason where a session can read it" {
  run_otel TELEMETRY_URL='http://telemetry.example.test'
  grep -q "MISS telemetry" "$TMP/etc/otel-setup.status"
}
