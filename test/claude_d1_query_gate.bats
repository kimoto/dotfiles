#!/usr/bin/env bats

# Tests for bin/claude_d1_query_gate.sh: a D1 query that names one table once
# passes; one whose cost can multiply, or one past the session's share, does not.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  HANDLER="$REPO_ROOT/bin/claude_d1_query_gate.sh"
  TMP="$(mktemp -d)"
  export HOME="$TMP/home"
  mkdir -p "$HOME"
  # No telemetry leaves a test.
  unset TELEMETRY_INGEST_TOKEN TELEMETRY_URL CLAUDE_D1_SESSION_ROWS
  TRANSCRIPT="$TMP/t.jsonl"
  : >"$TRANSCRIPT"
}

teardown() {
  rm -rf "$TMP"
}

# gate <sql>
gate() {
  jq -cn --arg t "$TRANSCRIPT" --arg q "$1" \
    '{hook_event_name:"PreToolUse", session_id:"s-1", transcript_path:$t,
      tool_name:"mcp__x__d1_database_query", tool_input:{database_id:"d", sql:$q}}' >"$TMP/p.json"
  run sh -c "'$HANDLER' <'$TMP/p.json'"
}

# answered <id> <rows_read> [tool name]: a call and the answer it got.
answered() {
  jq -cn --arg i "$1" --arg n "${3:-mcp__x__d1_database_query}" \
    '{type:"assistant", message:{content:[{type:"tool_use", id:$i, name:$n, input:{}}]}}' >>"$TRANSCRIPT"
  jq -cn --arg i "$1" --argjson r "$2" \
    '{type:"user", message:{content:[{type:"tool_result", tool_use_id:$i,
      content:[{type:"text", text:([{results:[], success:true, meta:{rows_read:$r}}] | tojson)}]}]}}' >>"$TRANSCRIPT"
}

passed() {
  [ "$status" -eq 0 ] && [ -z "$output" ]
}

denied() {
  [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e --arg w "$1" '.hookSpecificOutput
    | .permissionDecision == "deny" and (.permissionDecisionReason | contains($w))' >/dev/null
}

@test "one table, grouped and filtered, passes" {
  gate "SELECT substr(ts,1,10) d, count(*) n FROM events WHERE service='a' AND ts>='2026-01-01' GROUP BY 1,2 ORDER BY 1"
  passed
}

@test "a CTE read again inside EXISTS is stopped" {
  gate "WITH r AS (SELECT id, ts FROM events WHERE ts>='2026-01-01')
    SELECT count(*), sum(EXISTS(SELECT 1 FROM r r2 WHERE r2.ts>r.ts)) FROM r"
  denied 手元の
}

@test "a join, a comma join and an update from a subquery are stopped" {
  gate "select * from a join b on a.id=b.id"
  denied 手元の
  gate 'SELECT * FROM a, b'
  denied 手元の
  gate 'SELECT * FROM "a" x, "b" y WHERE x.i=y.i'
  denied 手元の
  gate "UPDATE a SET n=(SELECT count(*) FROM b WHERE b.i=a.i)"
  denied 手元の
}

@test "words in quotes and comments are not tables" {
  gate "SELECT 1 FROM a WHERE t='it''s from b join c' -- from d
    /* join e */ AND u IS NOT DISTINCT FROM 1 AND attrs->>'\$.\"from x\"'='1'"
  passed
}

@test "a query plan costs nothing, so any shape passes" {
  gate "EXPLAIN QUERY PLAN SELECT * FROM a JOIN b"
  passed
}

@test "a session past its share is stopped, whatever the shape" {
  answered c1 600000
  gate "SELECT 1 FROM a"
  passed
  answered c2 400000
  gate "SELECT 1 FROM a"
  denied 1000000
}

@test "an answer kept twice counts once, and other tools' text not at all" {
  answered c1 600000
  answered c1 600000
  answered c2 9000000 Bash
  gate "SELECT 1 FROM a"
  passed
}

@test "a payload or transcript it cannot read passes" {
  run sh -c "echo nope | '$HANDLER'"
  passed
  TRANSCRIPT="$TMP/none"
  gate "SELECT 1 FROM a"
  passed
}

@test "settings-cloud.json runs it on D1 queries only" {
  run jq -r '.hooks.PreToolUse[] | select(any(.hooks[]; .command | contains("claude_d1_query_gate"))) | .matcher' \
    "$REPO_ROOT/claudecode/settings-cloud.json"
  [ "$output" = '^mcp__.*__d1_database_query$' ]
}
