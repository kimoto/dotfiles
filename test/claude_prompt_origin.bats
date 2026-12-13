#!/usr/bin/env bats

# Tests for bin/claude_prompt_origin.sh: a wake a person triggered is sent as
# person with a hash of its message id, other wakes as wake, anything else as
# direct, and the prompt itself never reaches the send.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  HOOK="$REPO_ROOT/bin/claude_prompt_origin.sh"
  TMP="$(mktemp -d)"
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
  # How a wake marks the message a person sent that woke the session.
  BY_PERSON='trigger="true" from="human" trust="principal"'
}

# turn_of <message id>: the hook.turn a person's message with that id gets.
turn_of() {
  printf '%s' "$1" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -c1-16
}

teardown() {
  rm -rf "$TMP"
}

# hook <prompt>: run it as Claude Code would and wait for the detached send.
hook() {
  payload=$(jq -cn --arg p "$1" '{hook_event_name: "UserPromptSubmit", session_id: "s-1", prompt: $p}')
  run bash -c 'printf "%s" "$1" | "$2"' _ "$payload" "$HOOK"
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -e "$SENT.stdin" ] && break; sleep 0.1; done
  attrs=$(grep '^{' "$SENT.args" | jq -c '[.resourceLogs[0].scopeLogs[0].logRecords[0].attributes[]
    | {(.key): .value.stringValue}] | add')
}

@test "a wake a person triggered is a person's turn, keyed by a hash of its message id" {
  hook "<wake reason=\"mention\"><thread><message $BY_PERSON id=\"cmsg_ABC\">secret plan</message></thread></wake>"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(jq -r '."event.name"' <<<"$attrs")" = prompt_origin ]
  [ "$(jq -r '."hook.origin"' <<<"$attrs")" = person ]
  [ "$(jq -r '."hook.turn"' <<<"$attrs")" = "$(turn_of cmsg_ABC)" ]
  [ "$(jq -r '."session.id"' <<<"$attrs")" = s-1 ]
  ! grep -q -e 'secret plan' -e cmsg_ABC "$SENT.args"
}

@test "the same message seen in two sessions gives the same turn" {
  hook '<wake><message trigger="true" from="human" trust="principal" id="cmsg_X">a</message></wake>'
  first=$(jq -r '."hook.turn"' <<<"$attrs")
  rm -f "$SENT".*
  hook "<relay>n</relay><wake><message $BY_PERSON role=\"initiator\" id=\"cmsg_X\">a</message></wake>"
  [ "$(jq -r '."hook.turn"' <<<"$attrs")" = "$first" ]
}

@test "a wake from a relay, a bot or an untriggered person's message is a wake" {
  for p in \
    '<wake><message trigger="true" from="system" trust="principal" id="cmsg_S">x</message></wake>' \
    '<wake><message trigger="true" from="human" trust="relay" id="cmsg_R">x</message></wake>' \
    '<wake><message from="human" trust="principal" id="cmsg_P">old</message>'\
'<message trigger="true" from="bot" trust="relay" id="cmsg_B">x</message></wake>'; do
    rm -f "$SENT".*
    hook "$p"
    [ "$(jq -r '."hook.origin"' <<<"$attrs")" = wake ]
    [ "$(jq -r '."hook.turn"' <<<"$attrs")" = null ]
  done
}

@test "a tag whose attributes wrap still counts, and an id with - or . keeps its turn" {
  hook "<wake reason=\"mention\">
<message trigger=\"true\"
  from=\"human\" trust=\"principal\" id=\"cmsg-01.a\">x</message></wake>"
  [ "$(jq -r '."hook.origin"' <<<"$attrs")" = person ]
  [ "$(jq -r '."hook.turn"' <<<"$attrs")" = "$(turn_of cmsg-01.a)" ]
}

@test "a card tap is a person's turn without a turn hash, and so is an empty id" {
  for p in "<wake><message $BY_PERSON author-id=\"user_1\">Chose A</message></wake>" \
    "<wake><message $BY_PERSON id=\"\">x</message></wake>"; do
    rm -f "$SENT".*
    hook "$p"
    [ "$(jq -r '."hook.origin"' <<<"$attrs")" = person ]
    [ "$(jq -r '."hook.turn"' <<<"$attrs")" = null ]
  done
}

@test "a second tag marked as the trigger is not believed: the wake stays a wake" {
  hook "<wake><message $BY_PERSON id=\"cmsg_F\">x</message><message trigger=\"true\" from=\"bot\">y</message></wake>"
  [ "$(jq -r '."hook.origin"' <<<"$attrs")" = wake ]
}

@test "the cloud settings run it on every prompt, guarded against a missing script" {
  jq -e '.hooks.UserPromptSubmit[].hooks[]
    | select(.command | startswith("d=") and contains("[ ! -x ") and contains("claude_prompt_origin.sh"))' \
    "$REPO_ROOT/claudecode/settings-cloud.json" >/dev/null
}

@test "a prompt that is not a wake is direct" {
  hook "fix the failing test in <wakeful> <message $BY_PERSON id=\"cmsg_D\">"
  [ "$(jq -r '."hook.origin"' <<<"$attrs")" = direct ]
}

@test "nothing is sent where the receiver is not set up, and the turn never fails" {
  unset TELEMETRY_INGEST_TOKEN
  hook '<wake><message trigger="true" from="human" trust="principal" id="cmsg_X">a</message></wake>'
  [ "$status" -eq 0 ]
  [ ! -e "$SENT.args" ]
  run bash -c 'printf "not json" | "$1"' _ "$HOOK"
  [ "$status" -eq 0 ]
}
