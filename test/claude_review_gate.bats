#!/usr/bin/env bats

# Tests for bin/claude_review_gate.sh: the first PR create on a branch
# is stopped once for its text, and a push is never stopped.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd -P)"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/git_fixture_helpers.sh"
  isolate_git_env
  unset CLAUDE_CODE_REMOTE
  GATE="$REPO_ROOT/bin/claude_review_gate.sh"
  INSTALLER="$REPO_ROOT/bin/install_claude_review_gate.sh"
  SKILL="$REPO_ROOT/claudecode/skills/review-branch/SKILL.md"
  # Resolved, so paths match what git prints (macOS mktemp gives /var, git /private/var).
  TMP="$(cd "$(mktemp -d)" && pwd -P)"
  # Git Bash: git.exe prints C:/…, never /tmp/….
  if command -v cygpath >/dev/null 2>&1; then TMP="$(cygpath -ml "$TMP")"; fi
  export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state"
  mkdir -p "$HOME"
  SETTINGS="$HOME/.claude/settings.json"
  REPO="$TMP/repo"
  git init -q -b main "$REPO"
  git -C "$REPO" config user.name t
  git -C "$REPO" config user.email t@example.com
  git -C "$REPO" commit -q --allow-empty -m init
  git -C "$REPO" switch -q -c feat/x
  git -C "$REPO" commit -q --allow-empty -m work
}

teardown() {
  rm -rf "$TMP"
}

run_payload() {
  run bash -c "printf '%s' \"\$1\" | '$GATE'" _ "$1"
}

pre_bash() {
  run_payload "$(jq -cn --arg c "$1" --arg d "${2:-$REPO}" --arg t "${TOOL:-Bash}" \
    '{hook_event_name: "PreToolUse", session_id: "s1", cwd: $d, tool_name: $t, tool_input: {command: $c}}')"
}

pre_mcp() {
  run_payload "$(jq -cn --arg h "$1" --arg d "$TMP" \
    '{hook_event_name: "PreToolUse", session_id: "s1", cwd: $d, tool_name: "mcp__github__create_pull_request",
      tool_input: {owner: "o", repo: "r", head: $h, base: "main", title: "t"}}')"
}

# tr: a native jq.exe under Git Bash ends its lines with CR LF.
decision() { jq -r '.hookSpecificOutput.permissionDecision' <<<"$output" | tr -d '\r'; }
reason() { jq -r '.hookSpecificOutput.permissionDecisionReason' <<<"$output" | tr -d '\r'; }

with_remote() {
  git init -q --bare "$TMP/remote.git"
  git -C "$REPO" remote add origin "$TMP/remote.git"
  git -C "$REPO" push -q origin "$@"
}

@test "other Bash commands pass silently" {
  pre_bash "git status"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  pre_bash "grep -n 'gh pr create' notes.md"
  [ -z "$output" ]
}

@test "a push of any size passes silently, on a branch and straight to main" {
  seq 1 500 >"$REPO/big.txt"
  git -C "$REPO" add big.txt
  git -C "$REPO" commit -q -m big
  pre_bash "git push -u origin feat/x"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  git -C "$REPO" switch -q main
  git -C "$REPO" merge -q feat/x
  pre_bash "git push origin main # then gh pr create"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a PR create on the same line as a push is asked about" {
  pre_bash "git push -u origin feat/x && gh pr create --fill"
  [ "$(decision)" = deny ]
  [[ "$(reason)" == *"title and body"* ]]
}

@test "a PR create typed through the PowerShell tool is asked about" {
  TOOL=PowerShell pre_bash "gh pr create --fill"
  [ "$(decision)" = deny ]
}

@test "a PR create in a here-document is text, and one after it still counts" {
  pre_bash "cat >steps.md <<'MD'
gh pr create --fill
MD"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  pre_bash "cat >steps.md <<'MD'
text
MD
gh pr create --fill"
  [ "$(decision)" = deny ]
}

@test "an ask older than a month is forgotten at the next one" {
  mkdir -p "$XDG_STATE_HOME/claude-review-pr"
  touch -t 202001010000 "$XDG_STATE_HOME/claude-review-pr/old@1"
  touch "$XDG_STATE_HOME/claude-review-pr/recent@1"
  perl -e 'utime time - 5 * 86400, time - 5 * 86400, $ARGV[0]' "$XDG_STATE_HOME/claude-review-pr/recent@1"
  pre_bash "gh pr create --fill"
  [ "$(decision)" = deny ]
  [ ! -e "$XDG_STATE_HOME/claude-review-pr/old@1" ]
  [ -e "$XDG_STATE_HOME/claude-review-pr/recent@1" ]
}

@test "a jq that ends its lines with CR LF, as jq.exe does, still gets a PR create denied" {
  mkdir "$TMP/shim"
  printf '#!/bin/sh\n"%s" "$@" | awk '"'"'{ printf "%%s\\r\\n", $0 }'"'"'\n' "$(command -v jq)" >"$TMP/shim/jq"
  chmod +x "$TMP/shim/jq"
  PATH="$TMP/shim:$PATH" pre_bash "gh pr create --fill"
  [ "$(decision)" = deny ]
}

@test "the review-branch skill names every reviewer, and each exists as pinned" {
  full=$(sed -n '/^## 全体のレビュー/,/^## 終わったら/p' "$SKILL")
  # Codex is added beside correctness, never instead of it.
  grep -q '^1\. \*\*正しさ\*\*: `review-correctness` agent。$' <<<"$full"
  grep -q '^2\. \*\*Codex\*\*: .*codex-companion.mjs review --base' <<<"$full"
  # Without Codex, a second correctness reviewer that reads differently takes its place.
  grep -q '^2\. \*\*Codex\*\*: .*無い環境では、代わりに `review-correctness-checklist` agent。' <<<"$full"
  grep -q '`review-rules` agent' <<<"$full"
  grep -q 'codex-companion.mjs review --base' <<<"$full"
  # A subagent has no Agent tool, so the caller starts every reviewer itself, in one
  # message, and reads the findings only once every report is in.
  body=$(sed 1d <<<"$full")
  grep -q '1つのメッセージ' <<<"$body"
  grep -q 'Agent tool が無い' <<<"$body"
  grep -q 'そろうまで' <<<"$body"
  # The caller cannot choose how reports arrive, so the skill does not promise it.
  [ -z "$(grep 'まとめて届く' <<<"$body")" ]
  # Codex runs in Bash, whose foreground timeout a whole-branch review can outlast.
  grep -q '^2\. \*\*Codex\*\*: `run_in_background` で' <<<"$body"
  [ -z "$(grep 'まとめ役' "$SKILL")" ]
  grep -q 'どの係が出したか' <<<"$full"
  # Only correctness always runs; it picks the rest from the diff's content,
  # not the writer's stated purpose, and says so on lines the caller acts on.
  grep -q '^| 1 正しさ | いつも |$' <<<"$full"
  [ "$(grep -c '| いつも |' <<<"$full")" -eq 1 ]
  grep -q '正しさの `回す係:` に並んだ係を、1つのメッセージで `run_in_background: false` で' <<<"$full"
  agent_md="$REPO_ROOT/claudecode/agents/review-correctness.md"
  grep -q '^最後に `回す係:` の行を置き' "$agent_md"
  grep -q '`回さない係:` の行' "$agent_md"
  grep -q '渡された目的ではなく差分の中身で決める' "$agent_md"
  # A pick that cannot be read falls back to everyone, and the table is read
  # from the default branch, where no unreviewed edit can narrow it.
  grep -q '`全員` と答えたときは、表の全員を回す' <<<"$full"
  grep -q 'git show origin/HEAD:claudecode/skills/review-branch/SKILL.md' "$agent_md"
  grep -q '推論を渡さない\|推論を渡すと' "$SKILL"
  grep -q '却下した理由は渡さない' "$SKILL"
  for pair in review-refactor:refactor-sweep review-tests:test-sweep review-security:security-audit \
    review-speed:bottleneck-sweep; do
    agent=${pair%%:*} sweep=${pair#*:}
    grep -q "\`$agent\`" <<<"$full"
    want=$(sed -n '2,/^---$/s/^model: //p' "$REPO_ROOT/claudecode/agents/$agent.md")
    grep -q "${agent#review-} → $sweep（$want）" <<<"$full"
    grep -q "skills/$sweep/SKILL.md" "$REPO_ROOT/claudecode/agents/$agent.md"
    grep -q '^## 差分モード' "$REPO_ROOT/claudecode/skills/$sweep/SKILL.md"
  done
  grep -q '`review-portability` agent' <<<"$full"
  # A reviewer with no sweep still has a fallback where its agent is unlinked.
  grep -q 'sweep の無い correctness・correctness-checklist・rules・portability は.*dotfiles の `claudecode/agents/<名前>.md`' \
    <<<"$full"
  for agent in review-correctness review-correctness-checklist review-rules review-portability review-refactor \
    review-tests review-security review-speed; do
    want=sonnet
    case $agent in review-security | review-correctness) want=opus ;; esac
    sed -n '2,/^---$/p' "$REPO_ROOT/claudecode/agents/$agent.md" | grep -qx "model: $want"
    tools='Read, Grep, Glob, Bash'
    # The correctness reviewer runs the bundled /code-review, so it needs Skill.
    [ "$agent" != review-correctness ] || tools="$tools, Skill"
    sed -n '2,/^---$/p' "$REPO_ROOT/claudecode/agents/$agent.md" | grep -qx "tools: $tools"
    # Pinned, not inherited from whatever the calling session runs at.
    sed -n '2,/^---$/p' "$REPO_ROOT/claudecode/agents/$agent.md" | grep -qx 'effort: medium'
  done
  for agent in review-correctness review-correctness-checklist review-portability review-refactor review-tests \
    review-security review-speed; do
    sed -n '2,/^---$/p' "$REPO_ROOT/claudecode/agents/$agent.md" | grep -qx 'omitClaudeMd: true'
  done
}

@test "a machine that has linked the skill is pointed at its linked copy" {
  mkdir -p "$HOME/.claude/skills"
  ln -s "$REPO_ROOT/claudecode/skills/review-branch" "$HOME/.claude/skills/review-branch"
  pre_bash "gh pr create --fill"
  [[ "$(reason)" == *"the review-branch skill ($HOME/.claude/skills/review-branch/SKILL.md)"* ]]
}

@test "the first gh pr create on a branch is denied once, for its text" {
  pre_bash "gh pr create --fill"
  [ "$(decision)" = deny ]
  r="$(reason)"
  [[ "$r" == *"title and body"* ]]
  [[ "$r" == *"under PR の題と本文"* ]]
  grep -q '^## PR の題と本文' "$SKILL"
  sed -n '/^## PR の題と本文/,$p' "$SKILL" | grep -q '`review-rules` agent'
  pre_bash "gh pr create --fill"
  [ -z "$output" ]
}

@test "a PR create is asked once per branch, not again after commits on top" {
  pre_bash "gh pr create --fill"
  [ "$(decision)" = deny ]
  git -C "$REPO" commit -q --allow-empty -m "fixup! work"
  pre_bash "gh pr create --fill"
  [ -z "$output" ]
  git -C "$REPO" reset -q --hard main
  git -C "$REPO" commit -q --allow-empty -m "other work"
  git -C "$REPO" commit -q --allow-empty -m "more other work"
  pre_bash "gh pr create --fill"
  [ "$(decision)" = deny ]
}

@test "a create through the MCP tool is asked on its head branch" {
  pre_mcp feat/x
  [ "$(decision)" = deny ]
  pre_mcp feat/x
  [ -z "$output" ]
  pre_mcp feat/other
  [ "$(decision)" = deny ]
}

@test "a PR create is asked again once the line it was asked for is on the default branch" {
  with_remote main
  pre_bash "gh pr create --fill"
  [ "$(decision)" = deny ]
  git -C "$REPO" push -q origin feat/x:main
  git -C "$REPO" commit -q --allow-empty -m "next piece"
  pre_bash "gh pr create --fill"
  [ "$(decision)" = deny ]
}

@test "a PR create is asked again when the tip it was asked for is gone" {
  pre_bash "gh pr create --fill"
  [ "$(decision)" = deny ]
  # A tip git no longer has, as after a rebase and a gc.
  for f in "$XDG_STATE_HOME"/claude-review-pr/*; do
    echo 1111111111111111111111111111111111111111 >"$f"
  done
  pre_bash "gh pr create --fill"
  [ "$(decision)" = deny ]
}

@test "gh pr create --head names the branch, wherever the session stands" {
  pre_bash "gh pr create --head feat/x --fill" "$TMP"
  [ "$(decision)" = deny ]
  [[ "$(reason)" == *"PR for feat/x in"* ]]
  pre_bash "gh pr create --head feat/x --fill" "$TMP"
  [ -z "$output" ]
  pre_bash "gh pr create -H feat/other --fill" "$TMP"
  [ "$(decision)" = deny ]
  [[ "$(reason)" == *"PR for feat/other in"* ]]
}

@test "a CR in the command is dropped, as from a native jq.exe" {
  pre_bash $'gh pr create --head fea\rture --fill' "$TMP"
  [ "$(decision)" = deny ]
  [[ "$(reason)" == *"PR for feature in"* ]]
}

@test "a PR text check is asked again for a reused branch name elsewhere" {
  pre_bash "gh pr create --fill"
  [ "$(decision)" = deny ]
  git init -q -b feat/x "$TMP/other"
  git -C "$TMP/other" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
  pre_bash "gh pr create --fill" "$TMP/other"
  [ "$(decision)" = deny ]
  # The other repo's ask is its own record, not this one's.
  pre_bash "gh pr create --fill"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "install registers the gate before PR creation only, and uninstall removes it" {
  jq -n '{hooks: {Stop: [{matcher: "", hooks: [{type: "command",
    command: "[ ! -x \"$HOME/bin/claude_review_gate.sh\" ] || \"$HOME/bin/claude_review_gate.sh\""}]}]}}' \
    >"$TMP/old.json"
  mkdir -p "$HOME/.claude"
  cp "$TMP/old.json" "$SETTINGS"
  run "$INSTALLER"
  [ "$status" -eq 0 ]
  jq -e '.hooks.PreToolUse[] | select(.matcher == "Bash|PowerShell|mcp__.*__create_pull_request")
    | .hooks[].command | select(contains("claude_review_gate.sh"))' "$SETTINGS" >/dev/null
  run jq -e '.hooks.Stop[]?.hooks[].command | select(contains("claude_review_gate.sh"))' "$SETTINGS"
  [ "$status" -ne 0 ]
  first="$(cat "$SETTINGS")"
  "$INSTALLER"
  [ "$(cat "$SETTINGS")" = "$first" ]
  "$INSTALLER" --uninstall
  ! grep -q claude_review_gate.sh "$SETTINGS"
}

@test "the cloud settings run the same gate on the same events" {
  jq -e '.hooks.PreToolUse[] | select(.matcher == "Bash|PowerShell|mcp__.*__create_pull_request")
    | .hooks[].command | select(contains("claude_review_gate.sh"))' \
    "$REPO_ROOT/claudecode/settings-cloud.json" >/dev/null
  ! jq -e '.hooks.Stop[]?.hooks[].command | select(contains("claude_review_gate.sh"))' \
    "$REPO_ROOT/claudecode/settings-cloud.json" >/dev/null
}
