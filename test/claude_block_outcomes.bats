#!/usr/bin/env bats

# claude_block_outcomes.sh says what happened after each stopped call. What
# matters is that the outcomes are told apart, that a retry is matched to its
# stop and not to any later call, and that only fixed words come out.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/git_fixture_helpers.sh"
  isolate_git_env
  WORK="$(mktemp -d)"
  T="$WORK/t.jsonl"
}

teardown() {
  cd "$BATS_TEST_DIRNAME"
  rm -rf "$WORK"
}

outcomes() {
  run "$REPO_ROOT/bin/claude_block_outcomes.sh" "$@"
}

# The guard's own words, read from its script, so a rewording there turns this red.
guard_says() { # <first words> <lines>
  printf 'PreToolUse:Bash hook error: [hook]: '
  grep -A "$(($2 - 1))" "echo \"$1" "$BATS_TEST_DIRNAME/../bin/claude_privacy_lib.sh" | sed 's/^ *echo "//; s/"$//'
}
PRIVATE=$(guard_says 'This goes to a public repo, and' 1)
UNREAD=$(guard_says 'This goes to a public repo (or' 2)
DENIED='Permission for this action was denied by the auto mode classifier. Reason:'
CLASSIFIER="$DENIED [Destructive or Unwanted Actions] it deletes. More"

# One call and its result. ok is what the call printed when it went through.
call() { # <id> <tool> <input json> <text> [true when refused or failed]
  jq -nc --arg id "$1" --arg tool "$2" --argjson input "$3" \
    '{type:"assistant", timestamp:"2026-12-20T01:00:00Z",
      message:{role:"assistant", content:[{type:"tool_use", id:$id, name:$tool, input:$input}]}}' >>"$T"
  jq -nc --arg id "$1" --arg t "$4" --argjson err "${5:-false}" \
    '{type:"user", timestamp:"2026-12-20T01:00:01Z",
      message:{role:"user", content:[{type:"tool_result", tool_use_id:$id, is_error:$err, content:$t}]}}' >>"$T"
}
bash_call() { # <id> <command> <text> [true]
  call "$1" Bash "$(jq -nc --arg c "$2" '{command:$c}')" "$3" "${4:-false}"
}
prompt() { # <text>
  jq -nc --arg t "$1" '{type:"user", timestamp:"2026-12-20T01:00:02Z", message:{role:"user", content:$t}}' >>"$T"
}

@test "the same call that goes through later is told from one never tried again" {
  bash_call a 'git push  origin x' "$PRIVATE" true
  bash_call b 'git push origin x' done
  bash_call c 'rm -rf build' "$CLASSIFIER" true
  bash_call d 'ls' fine
  outcomes "$T"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$(printf '1\tprivacy_check\tprivate_text\tsame_call_passed')"* ]]
  [[ "$output" == *"$(printf '1\tauto_mode\tdestructive_or_unwanted_actions\tnot_retried')"* ]]
  [ "${#lines[@]}" -eq 2 ]
}

@test "a person writing before the retry is the owner letting it through; a wake is not" {
  bash_call a 'rm -rf build' "$CLASSIFIER" true
  prompt '<wake><message trigger="true" from="human" trust="principal" id="m1">yes, delete it</message></wake>'
  bash_call b 'rm -rf build' done
  outcomes "$T"
  [ "$output" = "$(printf '1\tauto_mode\tdestructive_or_unwanted_actions\towner_then_passed')" ]
  : >"$T"
  bash_call a 'rm -rf build' "$CLASSIFIER" true
  prompt '<wake><message trigger="true" from="bot" trust="relay" id="m1">ci is green</message></wake>'
  bash_call b 'rm -rf build' done
  outcomes "$T"
  [ "$output" = "$(printf '1\tauto_mode\tdestructive_or_unwanted_actions\tsame_call_passed')" ]
}

@test "pressing Allow is the owner's word; an automatic notice and a summary are not" {
  stopped_then() { # <isMeta> <text>
    : >"$T"
    bash_call a 'rm -rf build' "$CLASSIFIER" true
    jq -nc --argjson m "$1" --arg t "$2" '{type:"user", isMeta:$m, timestamp:"2026-12-20T01:00:02Z",
      message:{role:"user", content:$t}}' >>"$T"
    bash_call b 'rm -rf build' done
    outcomes "$T"
  }
  stopped_then true 'Permission granted for this exact command only.'
  [[ "$output" == *owner_then_passed ]]
  stopped_then true 'Permission granted for this exact call only.'
  [[ "$output" == *owner_then_passed ]]
  stopped_then false 'A message: <relay from="coordinator"><cited author="user">go</cited></relay>'
  [[ "$output" == *owner_then_passed ]]
  local text
  for text in 'Tool loaded.' 'Another Claude session sent a message: hi' \
    'A message: <relay from="coordinator"><note>hi</note></relay>' \
    '<task-notification>done</task-notification>' 'Stop hook feedback: commit it' \
    '[SYSTEM NOTIFICATION - NOT USER INPUT] done' 'This session is being continued from an earlier one'; do
    stopped_then false "$text"
    [[ "$output" == *same_call_passed ]]
  done
  stopped_then true 'any other text Claude Code adds'
  [[ "$output" == *same_call_passed ]]
}

@test "a reworked call counts as changed; an unrelated one of the same tool does not" {
  bash_call a 'git commit -m "about my home" && git push' "$PRIVATE" true
  bash_call b 'git commit --amend -m "a plain and much longer message than before"' done
  bash_call c 'curl -X DELETE https://a.example/one/two' "$CLASSIFIER" true
  bash_call d 'grep -rn needle src' fine
  outcomes "$T"
  [[ "$output" == *"$(printf '1\tprivacy_check\tprivate_text\tchanged_then_passed')"* ]]
  [[ "$output" == *"$(printf '1\tauto_mode\tdestructive_or_unwanted_actions\tnot_retried')"* ]]
}

@test "each guard's stop is told from unrelated work and from its rework" {
  local case said why
  for case in "$PRIVATE|privacy_check" 'gitleaks found what looks like a secret|secret_scan' \
    'This push publishes 3 commits|review_gate'; do
    why="${case#*|}"
    said="PreToolUse:Bash hook error: ${case%|*}"
    : >"$T"
    bash_call a 'git commit -m "one two three four" && git push' "$said" true
    bash_call b 'ls' fine
    outcomes "$T"
    [[ "$output" == "$(printf '1\t%s\t' "$why")"*not_retried ]]
    bash_call c 'git commit -m "wholly other and longer words, five six seven" && git push -u origin x' done
    outcomes "$T"
    [[ "$output" == "$(printf '1\t%s\t' "$why")"*changed_then_passed ]]
  done
}

@test "a retry that fails or is stopped again is not a pass" {
  bash_call a 'git push' "$PRIVATE" true
  bash_call b 'git push' "$PRIVATE" true
  bash_call c 'git push' 'Exit code 1' true
  outcomes "$T"
  [ "$output" = "$(printf '2\tprivacy_check\tprivate_text\tnot_retried')" ]
}

@test "a push long after the stop is other work" {
  bash_call a 'git push origin one' "$PRIVATE" true
  for i in $(seq 1 40); do bash_call "n$i" "ls $i" fine; done
  bash_call z 'git push origin two' done
  outcomes "$T"
  [ "$output" = "$(printf '1\tprivacy_check\tprivate_text\tnot_retried')" ]
}

@test "the route a guard asks for is its own outcome" {
  call a mcp__claude-code-remote__send_later '{"delay_minutes":600}' \
    'send_later ではなく、create_trigger の一回きり（run_once_at・新しいセッション）に、' true
  # The recorded decision, as this refusal carries no wording of Claude Code's.
  jq -c 'if .type == "user" then .permissionDecision = {decision:"reject", source:"hook"} else . end' "$T" >"$T.n"
  mv "$T.n" "$T"
  call b mcp__claude-code-remote__create_trigger '{"name":"x"}' made
  outcomes "$T"
  [ "$output" = "$(printf '1\tsend_later_gate\tcold_wake\tother_route')" ]
}

@test "the D1 gate's stops keep their own names" {
  for q in "SELECT * FROM a, b" "SELECT 1 FROM a" "SELECT 2 FROM a" "SELECT 3 FROM a"; do
    share=1000000
    [ "$q" != "SELECT 1 FROM a" ] || share=0
    why=$(jq -cn --arg q "$q" --arg t "$WORK/d1.jsonl" '{hook_event_name:"PreToolUse",
      transcript_path:$t, tool_input:{sql:$q}}' >"$WORK/p.json"
      # The plan this session saw of the last one, and of no other.
      jq -cn '{message:{content:[{type:"tool_use", id:"p", name:"mcp__x__d1_database_query",
          input:{sql:"EXPLAIN QUERY PLAN SELECT 3 FROM a"}}]}},
        {message:{content:[{type:"tool_result", tool_use_id:"p",
          content:"[{\"detail\":\"SCAN a\"}]"}]}}' >"$WORK/d1.jsonl"
      env -u TELEMETRY_URL -u TELEMETRY_INGEST_TOKEN CLAUDE_D1_SESSION_ROWS="$share" \
        "$REPO_ROOT/bin/claude_d1_query_gate.sh" <"$WORK/p.json" |
        jq -r .hookSpecificOutput.permissionDecisionReason)
    call "$q" mcp__x__d1_database_query '{"sql":"x"}' "$why" true
  done
  jq -c 'if .type == "user" then .permissionDecision = {decision:"reject", source:"hook"} else . end' "$T" >"$T.n"
  mv "$T.n" "$T"
  outcomes "$T"
  for why in many_tables session_rows no_plan full_walk; do
    [[ "$output" == *"d1_query_gate"*"$why"* ]]
  done
}

@test "a check that could not run is told from one that found something" {
  bash_call a 'git push' "$UNREAD" true
  outcomes "$T"
  [ "$output" = "$(printf '1\tprivacy_check\tcould_not_review\tunknown')" ]
}

@test "a cloud events page reads like a local transcript" {
  jq -nc --arg t "$CLASSIFIER" '{ccr:{data:[
    {created_at:"2026-12-20T02:00:00Z", assistant:{internal_anthropic_catchall:{message:{role:"assistant",
      content:[{type:"tool_use",id:"x",name:"Bash",input:{command:"rm a"}}]}}}},
    {created_at:"2026-12-20T02:00:01Z", user:{internal_anthropic_catchall:{
      message:{role:"user", content:[
        {type:"tool_result",tool_use_id:"x",is_error:true,content:[{type:"text",text:$t}]}]},
      tool_result_meta:[{id:"x",permission_decision:{decision:"reject",reason_type:"classifier"}}]}}},
    {created_at:"2026-12-20T02:00:02Z", assistant:{internal_anthropic_catchall:{message:{role:"assistant",
      content:[{type:"text",text:"I left it."}]}}}}
  ]}}' >"$WORK/page.json"
  outcomes "$WORK/page.json"
  [ "$output" = "$(printf '1\tauto_mode\tdestructive_or_unwanted_actions\tnot_retried')" ]
}

@test "nothing of the command, the reason or an unknown category is printed" {
  bash_call a 'curl https://secret-host.example/tok_abc' \
    "$DENIED [My Private Words] secret-host" true
  outcomes "$T"
  [ "$output" = "$(printf '1\tauto_mode\tother\tunknown')" ]
  outcomes --each "$T"
  [[ "$output" =~ ^[0-9a-f]{12}$'\t'auto_mode$'\t'other$'\t'unknown$ ]]
}

@test "a stop seen twice counts once, and --since leaves out older days" {
  bash_call a 'git push' "$PRIVATE" true
  cp "$T" "$WORK/again.jsonl"
  outcomes "$T" "$WORK/again.jsonl"
  [ "$output" = "$(printf '1\tprivacy_check\tprivate_text\tunknown')" ]
  bash_call b 'git push' done
  outcomes "$WORK/again.jsonl" "$T"
  [ "$output" = "$(printf '1\tprivacy_check\tprivate_text\tsame_call_passed')" ]
  outcomes --since 2026-12-21 "$T"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a wrong day or option is refused" {
  outcomes --since yesterday "$T"
  [ "$status" -eq 2 ]
  outcomes --all "$T"
  [ "$status" -eq 2 ]
}
