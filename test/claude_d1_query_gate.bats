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

# planned <sql> <detail>: this session looked at the plan of the query, and what it said.
planned() {
  jq -cn --arg q "EXPLAIN QUERY PLAN $1" \
    '{type:"assistant", message:{content:[{type:"tool_use", id:"p",
      name:"mcp__x__d1_database_query", input:{sql:$q}}]}}' >>"$TRANSCRIPT"
  jq -cn --arg d "$2" '{type:"user", message:{content:[{type:"tool_result", tool_use_id:"p",
      content:[{type:"text", text:([{results:[{id:2, detail:$d}], meta:{rows_read:0}}] | tojson)}]}]}}' >>"$TRANSCRIPT"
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
  q="SELECT substr(ts,1,10) d, count(*) n FROM events WHERE service='a' AND ts>='2026-01-01' GROUP BY 1,2 ORDER BY 1"
  planned "$q" 'SEARCH events USING INDEX events_service_ts (service=? AND ts>?)'
  gate "$q"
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

@test "a quote inside a quote, a missing space or a second statement hides no join" {
  for q in 'SELECT "--" FROM a JOIN b ON 1' "SELECT \"a'b\" FROM x JOIN y ON x.i=y.i WHERE c='z'" \
    'SELECT * FROM"a" JOIN"b"' 'SELECT * FROM (a), b' \
    'EXPLAIN QUERY PLAN SELECT 1; SELECT * FROM a JOIN b' $'SELECT * FROM a JOIN b ON\nexplain query plan'; do
    gate "$q"
    denied 手元の
  done
}

@test "the elements of one JSON value are not a second table" {
  q="SELECT value FROM json_each('[1]', '\$')"
  planned "$q" 'SEARCH json_each VIRTUAL TABLE INDEX 1:'
  gate "$q"
  passed
  q="SELECT value FROM json_each(json_extract('{}', '\$.a'), '\$')"
  planned "$q" 'SEARCH json_each VIRTUAL TABLE INDEX 1:'
  gate "$q"
  passed
}

@test "words in quotes and comments are not tables" {
  q="SELECT 1 FROM a WHERE t='it''s from b join c' -- from d
    /* join e */ AND u IS NOT DISTINCT FROM 1 AND attrs->>'\$.\"from x\"'='1'"
  planned "$q" 'SEARCH a USING INDEX i (t=?)'
  gate "$q"
  passed
}

@test "a query whose plan was not looked at is stopped, and told how to look" {
  gate "SELECT 1 FROM a WHERE x=1"
  denied 'EXPLAIN QUERY PLAN'
  planned "SELECT 1 FROM a WHERE x=2" 'SEARCH a USING INDEX i (x=?)'
  gate "SELECT 1 FROM a WHERE x=1"
  denied 'EXPLAIN QUERY PLAN'
}

@test "a plan that failed to answer is not a plan" {
  planned "SELECT 1 FROM a" x
  sed -i.bak 's/detail/error/' "$TRANSCRIPT"
  gate "SELECT 1 FROM a"
  denied 'EXPLAIN QUERY PLAN'
}

@test "a plan that walks the table is stopped, unless the query says the table is small" {
  planned "SELECT 1 FROM a WHERE x=1;" 'SCAN a USING COVERING INDEX i'
  gate "SELECT 1  FROM a WHERE x=1"
  denied SCAN
  planned "SELECT 1 FROM a WHERE n='walk ok'" 'SCAN a'
  gate "SELECT 1 FROM a WHERE n='walk ok'"
  denied SCAN
  gate "SELECT 1 FROM a WHERE x=1 /* walk ok: 40 rows */"
  passed
}

# blank <sql>: this session asked for the plan, and D1 answered with no steps.
blank() {
  jq -cn --arg q "EXPLAIN QUERY PLAN $1" \
    '{type:"assistant", message:{content:[{type:"tool_use", id:"b",
      name:"mcp__x__d1_database_query", input:{sql:$q}}]}}' >>"$TRANSCRIPT"
  jq -cn '{type:"user", message:{content:[{type:"tool_result", tool_use_id:"b",
      content:[{type:"text", text:([{results:[], success:true}] | tojson)}]}]}}' >>"$TRANSCRIPT"
}

@test "an empty plan lets a row or a table in, and asks about the rest" {
  for q in "INSERT INTO t VALUES (1)" "CREATE TABLE x (a)"; do
    blank "$q"
    gate "$q"
    passed
  done
  blank "CREATE INDEX i ON t(a)"
  gate "CREATE INDEX i ON t(a)"
  denied SCAN
  gate "CREATE INDEX i ON t(a) /* walk ok: 40 */"
  passed
  planned "SELECT 1" "SCAN CONSTANT ROW"
  gate "SELECT 1"
  passed
}

@test "the plan of one text is not the plan of another" {
  planned "SELECT * FROM t WHERE n='x--1'" "SEARCH t USING INDEX i (n=?)"
  gate "SELECT * FROM t WHERE n='x--2' AND k>0"
  denied EXPLAIN
  gate "SELECT * FROM t WHERE n='X--1'"
  denied EXPLAIN
}

@test "a query plan costs nothing, so any shape passes" {
  gate "EXPLAIN QUERY PLAN SELECT * FROM a JOIN b"
  passed
}

@test "a session past its share is stopped, whatever the shape" {
  planned "SELECT 1 FROM a" 'SEARCH a USING INDEX i (x=?)'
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
  export CLAUDE_D1_SESSION_ROWS=1e3
  answered c2 9000000 Bash
  planned "SELECT 1 FROM a" 'SEARCH a USING INDEX i (x=?)'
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
