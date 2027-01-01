#!/usr/bin/env bats

# Tests for bin/claude_context_used.sh: the one reading of "how big is the
# context now" that the context hooks share. A wrong number here makes every
# hook that acts on it fire too early, too late, or never.

setup() {
  SCRIPT="$BATS_TEST_DIRNAME/../bin/claude_context_used.sh"
  TMP="$(mktemp -d)"
  T="$TMP/t.jsonl"
}

teardown() {
  rm -rf "$TMP"
}

@test "adds uncached, cache-write and cache-read tokens of the last turn" {
  printf '%s%s\n' '{"type":"assistant","message":{"usage":{"input_tokens":1,' \
    '"cache_creation_input_tokens":20,"cache_read_input_tokens":300}}}' >"$T"
  run "$SCRIPT" "$T"
  [ "$status" -eq 0 ]
  [ "$output" = "321" ]
}

@test "the latest turn wins over an earlier one" {
  {
    echo '{"type":"assistant","message":{"usage":{"input_tokens":5000}}}'
    echo '{"type":"assistant","message":{"usage":{"input_tokens":7}}}'
  } >"$T"
  run "$SCRIPT" "$T"
  [ "$output" = "7" ]
}

@test "a subagent turn after the main one is not the context size" {
  {
    echo '{"type":"assistant","isSidechain":false,"message":{"usage":{"input_tokens":900}}}'
    echo '{"type":"assistant","isSidechain":true,"message":{"usage":{"input_tokens":5}}}'
  } >"$T"
  run "$SCRIPT" "$T"
  [ "$output" = "900" ]
}

@test "a line that does not parse is skipped, not the end of the reading" {
  {
    echo '{"type":"assistant","message":{"usage":{"input_tokens":1}}}'
    echo '{"type":"assistant","message":{"usa'
    echo '{"type":"assistant","message":{"usage":{"input_tokens":42}}}'
  } >"$T"
  run "$SCRIPT" "$T"
  [ "$output" = "42" ]
}

@test "only the tail of a long transcript is read" {
  echo '{"type":"assistant","message":{"usage":{"input_tokens":42}}}' >"$T"
  for _ in $(seq 150); do echo '{"type":"user"}'; done >>"$T"
  run "$SCRIPT" "$T"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "prints nothing, and exits 0, when the size cannot be read" {
  : >"$T"
  run "$SCRIPT" "$T"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  echo '{"type":"assistant","message":{}}' >"$T"
  run "$SCRIPT" "$T"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run "$SCRIPT" "$TMP/missing.jsonl"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}
