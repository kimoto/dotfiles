#!/usr/bin/env bats

# Tests for bin/claude_hook_report.sh: a denial is sent as one hook_denied
# event naming the script and a fixed reason, the token reaches curl only on
# stdin, and nothing is sent where the receiver is not set up or the words
# are not plain.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/git_fixture_helpers.sh"
  isolate_git_env
  REPORT="$REPO_ROOT/bin/claude_hook_report.sh"
  TMP="$(mktemp -d)"
  # A curl that records its argv and stdin instead of sending.
  mkdir -p "$TMP/bin"
  cat >"$TMP/bin/curl" <<'SH'
#!/bin/bash
printf '%s\n' "$@" >"$SENT.args"
cat >"$SENT.stdin"
SH
  chmod +x "$TMP/bin/curl"
  export PATH="$TMP/bin:$PATH" SENT="$TMP/sent"
  export TELEMETRY_INGEST_TOKEN=tok123 TELEMETRY_URL=https://receiver.example
  unset OTEL_EXPORTER_OTLP_LOGS_ENDPOINT
}

teardown() {
  rm -rf "$TMP"
}

# report <args...>: run it and wait for the detached send.
report() {
  run "$REPORT" "$@"
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -e "$SENT.stdin" ] && break; sleep 0.1; done
}

@test "a denial is sent with the script, the reason and the session; the token only on stdin" {
  report review_gate push_unreviewed sess-1
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  grep -qx 'https://receiver.example/v1/logs' "$SENT.args"
  ! grep -q tok123 "$SENT.args"
  grep -q 'Authorization: Bearer tok123' "$SENT.stdin"
  grep -q 'x-ingest-key: tok123' "$SENT.stdin"
  body=$(grep '^{' "$SENT.args")
  attrs=$(jq -c '[.resourceLogs[0].scopeLogs[0].logRecords[0].attributes[]
    | {(.key): .value.stringValue}] | add' <<<"$body")
  [ "$(jq -r '."event.name"' <<<"$attrs")" = hook_denied ]
  [ "$(jq -r '."hook.script"' <<<"$attrs")" = review_gate ]
  [ "$(jq -r '."hook.why"' <<<"$attrs")" = push_unreviewed ]
  [ "$(jq -r '."session.id"' <<<"$attrs")" = sess-1 ]
  [ "$(jq -r '.resourceLogs[0].resource.attributes[0].value.stringValue' <<<"$body")" = claude-hooks ]
}

# The token goes wherever the endpoint says, so a generic OTLP variable that
# some other tool or an opened repo's settings points elsewhere must not move it.
@test "the generic OTLP endpoint does not redirect the token away from TELEMETRY_URL" {
  export OTEL_EXPORTER_OTLP_LOGS_ENDPOINT=https://other.example/v1/logs
  report review_gate pr_text
  grep -qx 'https://receiver.example/v1/logs' "$SENT.args"
  ! grep -q other.example "$SENT.args"
}

@test "a generic OTLP endpoint without TELEMETRY_URL sends nothing and says why on stderr" {
  export OTEL_EXPORTER_OTLP_LOGS_ENDPOINT=https://other.example/v1/logs
  unset TELEMETRY_URL
  run --separate-stderr "$REPORT" review_gate pr_text
  [ "$status" -eq 0 ]
  [[ $stderr == *"TELEMETRY_URL is not set"* ]]
  sleep 0.3
  [ ! -e "$SENT.args" ]
}

@test "nothing is sent without a token, without https, or with words that are not plain" {
  for case in no-token http text session; do
    rm -f "$SENT".*
    case $case in
      no-token) TELEMETRY_INGEST_TOKEN="" run "$REPORT" review_gate pr_text ;;
      http) TELEMETRY_URL=http://receiver.example run "$REPORT" review_gate pr_text ;;
      text) run "$REPORT" review_gate "git push origin main" ;;
      session) run "$REPORT" review_gate pr_text 's;rm -rf /' ;;
    esac
    [ "$status" -eq 0 ]
    sleep 0.3
    if [ "$case" = session ]; then
      # A bad session id is dropped, not the report.
      ! grep -q 'rm -rf' "$SENT.args"
    else
      [ ! -e "$SENT.args" ]
    fi
  done
}

@test "the review gate reports its stops by kind" {
  export XDG_STATE_HOME="$TMP/state" HOME="$TMP/home"
  git init -q -b feat/x "$TMP/repo"
  # Past the gate's line budget, so the push is stopped.
  seq 1 150 >"$TMP/repo/f.txt"
  git -C "$TMP/repo" add f.txt
  git -C "$TMP/repo" -c user.name=t -c user.email=t@example.com commit -q -m init
  payload=$(jq -cn --arg d "$TMP/repo" '{hook_event_name: "PreToolUse", session_id: "s1", cwd: $d,
    tool_name: "Bash", tool_input: {command: "git push"}}')
  run bash -c 'printf "%s" "$1" | "$2"' _ "$payload" "$REPO_ROOT/bin/claude_review_gate.sh"
  [[ "$output" == *deny* ]]
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -e "$SENT.args" ] && break; sleep 0.1; done
  grep -q '"push_unreviewed"' "$SENT.args"
}

# The token is written into a curl config line, so a quote, a backslash or a
# line break in it would break that line; such a token is not sent at all.
@test "a token that would break the curl config line is not sent" {
  export TELEMETRY_INGEST_TOKEN='to"k\\1'
  report review_gate pr_text
  [ "$status" -eq 0 ]
  [ ! -e "$SENT.stdin" ]
}
