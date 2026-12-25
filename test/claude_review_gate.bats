#!/usr/bin/env bats

# Tests for bin/claude_review_gate.sh: a push carrying unreviewed commits is
# stopped once for a code review, later pushes that build on it go through, and
# the first PR create on a branch is stopped once for its text.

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
  big_commit work
}

# big_commit <msg> [repo]: a commit past the review budget, as new work is.
big_commit() {
  seq 1 150 >"${2:-$REPO}/$1.txt"
  git -C "${2:-$REPO}" add "$1.txt"
  git -C "${2:-$REPO}" commit -q -m "$1"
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

# The next push on the branch is judged afresh, as if never stopped.
forget_stops() { rm -rf "$XDG_STATE_HOME/claude-review-pushed"; }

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
  pre_bash "echo 'git push'"
  [ -z "$output" ]
}

@test "a first push of unreviewed commits is denied with the review to run" {
  pre_bash "git push -u origin feat/x"
  [ "$status" -eq 0 ]
  [ "$(decision)" = deny ]
  r="$(reason)"
  [[ "$r" == *"publishes 150 changed lines on feat/x"* ]]
  [[ "$r" == *"over the 100-line budget"* ]]
  [[ "$r" == *"the review-branch skill ($SKILL)"* ]]
  [[ "$r" == *"\`$GATE mark $REPO s1\`"* ]]
  [[ "$r" == *"push again"* ]]
  # Docs still get the correctness reviewer, so they are no reason to skip.
  [[ "$r" == *"need no review (a revert)"* ]]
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

@test "a push typed through the PowerShell tool is stopped, in each spelling PowerShell runs" {
  for c in "git push -u origin feat/x" "git.exe push -u origin feat/x" '& "git" push -u origin feat/x' \
    "& 'C:\\Program Files\\Git\\cmd\\git.exe' push -u origin feat/x" 'g`it push -u origin feat/x' \
    "GIT.EXE push -u origin feat/x" 'git pu`sh -u origin feat/x' "Git push -u origin feat/x" \
    '& C:\Progra~1\Git\cmd\git.exe push -u origin feat/x'; do
    XDG_STATE_HOME="$TMP/state-$RANDOM" TOOL=PowerShell pre_bash "$c"
    [ "$status" -eq 0 ]
    [ "$(decision)" = deny ] || { echo "passed: $c"; false; }
  done
}

@test "git.exe typed in Bash is git too" {
  pre_bash "git.exe push -u origin feat/x"
  [ "$(decision)" = deny ]
}

@test "Set-Location before a PowerShell push moves the gate as cd does" {
  mkdir "$TMP/elsewhere"
  for c in "Set-Location $REPO" "Set-Location -Path $REPO" "sl -LiteralPath:$REPO" "Set-Location -L $REPO" \
    "cd -Path $REPO" "Push-Location $REPO" "pushd $REPO"; do
    XDG_STATE_HOME="$TMP/state-$RANDOM" TOOL=PowerShell \
      pre_bash "$c; git push -u origin feat/x" "$TMP/elsewhere"
    [ "$(decision)" = deny ] || { echo "passed: $c"; false; }
  done
}

@test "a PowerShell push continued with a backtick names its branch, not the next line" {
  git -C "$REPO" switch -q main
  "$GATE" mark "$REPO" s1
  TOOL=PowerShell pre_bash "git push origin \`
feat/x"
  [ "$(decision)" = deny ]
}

@test "a branch is stopped once; fixups on top and an amended tip go through" {
  pre_bash "git push"
  [ "$(decision)" = deny ]
  pre_bash "git push"
  [ -z "$output" ]
  git -C "$REPO" commit -q --allow-empty -m "fixup! work"
  pre_bash "git push"
  [ -z "$output" ]
  git -C "$REPO" commit -q --amend --allow-empty -m "fixup! work, reworded"
  pre_bash "git push"
  [ -z "$output" ]
}

@test "an amended tip still carries its work, so it is stopped again" {
  pre_bash "git push"
  [ "$(decision)" = deny ]
  git -C "$REPO" commit -q --amend -m "work, reworded"
  pre_bash "git push"
  [ "$(decision)" = deny ]
}

@test "one new commit after a reset is not taken for an amend" {
  pre_bash "git push"
  [ "$(decision)" = deny ]
  git -C "$REPO" reset -q --hard main
  big_commit other
  pre_bash "git push"
  [ "$(decision)" = deny ]
}

@test "once the stopped line is on the default branch, new work there is stopped again" {
  git -C "$REPO" switch -q main
  big_commit direct
  pre_bash "git push origin main"
  [ "$(decision)" = deny ]
  with_remote main
  big_commit next
  pre_bash "git push origin main"
  [ "$(decision)" = deny ]
}

@test "a branch reset away from the stopped line is stopped again" {
  pre_bash "git push"
  [ "$(decision)" = deny ]
  git -C "$REPO" reset -q --hard main
  big_commit other
  pre_bash "git push"
  [ "$(decision)" = deny ]
}

@test "a direct push to main is stopped the same way" {
  git -C "$REPO" switch -q main
  big_commit direct
  pre_bash "git push origin main"
  [ "$(decision)" = deny ]
  [[ "$(reason)" == *"on main"* ]]
}

@test "a reviewed HEAD, or nothing unpublished, pushes silently" {
  "$GATE" mark "$REPO" s1
  pre_bash "git push"
  [ -z "$output" ]
  git -C "$REPO" switch -q main
  with_remote main
  pre_bash "git push"
  [ -z "$output" ]
}

@test "a push let through by a review is a line too: fixes on top go through" {
  "$GATE" mark "$REPO" s1
  pre_bash "git push"
  [ -z "$output" ]
  git -C "$REPO" commit -q --allow-empty -m "fix CI"
  pre_bash "git push"
  [ -z "$output" ]
}

@test "a line started by a reviewed push ends at a reset, as a stopped one does" {
  "$GATE" mark "$REPO" s1
  pre_bash "git push"
  [ -z "$output" ]
  git -C "$REPO" reset -q --hard main
  big_commit other
  pre_bash "git push"
  [ "$(decision)" = deny ]
}

@test "a small change no review has seen fits the budget and pushes silently" {
  git -C "$REPO" switch -q -c feat/small main
  seq 1 100 >"$REPO/small.txt"
  git -C "$REPO" add small.txt
  git -C "$REPO" commit -q -m small
  pre_bash "git push"
  [ -z "$output" ]
}

@test "small pushes after a review add up, and the one past the budget is stopped" {
  "$GATE" mark "$REPO" s1
  with_remote main feat/x
  for n in 1 2 3; do
    seq 1 40 >"$REPO/part$n.txt"
    git -C "$REPO" add "part$n.txt"
    git -C "$REPO" commit -q -m "part $n"
    pre_bash "git push"
    [ "$n" -lt 3 ] || break
    [ -z "$output" ]
    git -C "$REPO" push -q origin feat/x
  done
  [ "$(decision)" = deny ]
  [[ "$(reason)" == *"120 changed lines"* ]]
}

@test "work kept on a branch after it was squash-merged is counted from the last stop" {
  with_remote feat/x
  "$GATE" mark "$REPO" s1
  git -C "$REPO" switch -q main
  git -C "$REPO" merge -q --squash feat/x
  git -C "$REPO" commit -q -m "squash of feat/x"
  git -C "$REPO" push -q origin main
  git -C "$REPO" switch -q feat/x
  big_commit after
  pre_bash "git push"
  [ "$(decision)" = deny ]
  pre_bash "git push"
  [ -z "$output" ]
  big_commit later
  pre_bash "git push"
  [ "$(decision)" = deny ]
}

@test "lines hidden as binary, in a merge, or in a move still count" {
  work=$(git -C "$REPO" rev-parse HEAD)
  "$GATE" mark "$REPO" s1
  printf '* -diff\n' >"$REPO/.gitattributes"
  git -C "$REPO" add .gitattributes
  big_commit hidden
  pre_bash "git push"
  [ "$(decision)" = deny ]

  forget_stops
  git -C "$REPO" reset -q --hard "$work"
  git -C "$REPO" switch -q main
  git -C "$REPO" commit -q --allow-empty -m "main moved"
  git -C "$REPO" switch -q feat/x
  git -C "$REPO" merge -q --no-commit main
  seq 1 150 >"$REPO/in-merge.txt"
  git -C "$REPO" add in-merge.txt
  git -C "$REPO" commit -q -m merge
  pre_bash "git push"
  [ "$(decision)" = deny ]

  forget_stops
  git -C "$REPO" reset -q --hard "$work"
  "$GATE" mark "$REPO" s1
  git -C "$REPO" mv work.txt moved.txt
  git -C "$REPO" commit -q -m move
  pre_bash "git push"
  [ "$(decision)" = deny ]
}

@test "a jq that ends its lines with CR LF, as jq.exe does, still gets a push denied" {
  mkdir "$TMP/shim"
  printf '#!/bin/sh\n"%s" "$@" | awk '"'"'{ printf "%%s\\r\\n", $0 }'"'"'\n' "$(command -v jq)" >"$TMP/shim/jq"
  chmod +x "$TMP/shim/jq"
  PATH="$TMP/shim:$PATH" pre_bash "git push -u origin feat/x"
  [ "$(decision)" = deny ]
}

@test "a cd to a Windows drive path is followed, in either slash" {
  command -v cygpath >/dev/null 2>&1 || skip "drive paths exist only under Git Bash"
  pre_bash "cd '$(cygpath -w "$REPO")' && git push" "$TMP"
  [ "$(decision)" = deny ]
}

@test "git -C names the repo, wherever the session stands" {
  pre_bash "git -C '$REPO' push" "$TMP"
  [ "$(decision)" = deny ]
  [[ "$(reason)" == *"\`$GATE mark $REPO s1\`"* ]]
}

@test "a machine that has linked the skill is pointed at its linked copy" {
  mkdir -p "$HOME/.claude/skills"
  ln -s "$REPO_ROOT/claudecode/skills/review-branch" "$HOME/.claude/skills/review-branch"
  pre_bash "git push"
  [[ "$(reason)" == *"the review-branch skill ($HOME/.claude/skills/review-branch/SKILL.md)"* ]]
}

@test "commits after the mark are stopped at the next push, named from the mark" {
  "$GATE" mark "$REPO" s1
  marked="$(git -C "$REPO" rev-parse HEAD)"
  big_commit fix
  pre_bash "git push"
  [ "$(decision)" = deny ]
  r="$(reason)"
  [[ "$r" == *"150 changed lines on feat/x that no review has seen"* ]]
  [[ "$r" == *"log -p --diff-merges=remerge $marked..feat/x --not --remotes\`"* ]]
  [[ "$r" == *"\`$GATE mark $REPO s1\`"* ]]
  # How widely to look is the agent's call, and the skill says so.
  grep -q '最終的な差分を通しで' "$SKILL"
}

@test "after one stop, commits past later marks go through" {
  "$GATE" mark "$REPO" s1
  big_commit c1
  pre_bash "git push"
  [ "$(decision)" = deny ]
  for n in 2 3; do
    "$GATE" mark "$REPO" s1
    git -C "$REPO" commit -q --allow-empty -m "c$n"
    pre_bash "git push"
    [ -z "$output" ]
  done
}

@test "a branch name with shell syntax is quoted in the command to paste" {
  git -C "$REPO" switch -q -c 'x$(id)'
  pre_bash "git push"
  [[ "$(reason)" == *'log -p --diff-merges=remerge x\$\(id\) --not --remotes'* ]]
}

@test "a mark without a session survives a mark made in another repo" {
  "$GATE" mark "$REPO"
  git init -q -b main "$TMP/third"
  git -C "$TMP/third" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
  (cd "$TMP/third" && "$GATE" mark "$TMP/third" s1)
  pre_bash "git push"
  [ -z "$output" ]
}

@test "a repo path with a quote is quoted in the commands to paste" {
  q="$TMP/it's"
  git init -q -b main "$q"
  seq 1 150 >"$q/f.txt"
  git -C "$q" add f.txt
  git -C "$q" -c user.name=t -c user.email=t@example.com commit -q -m init
  pre_bash "git push" "$q"
  r="$(reason)"
  [[ "$r" == *"git -C $(printf '%q' "$q") log -p --diff-merges=remerge main"* ]]
  [[ "$r" == *"mark $(printf '%q' "$q") s1"* ]]
}

@test "a mark left behind by a rebase gives a full review again" {
  "$GATE" mark "$REPO" s1
  git -C "$REPO" commit -q --amend --allow-empty -m reworded
  pre_bash "git push"
  [[ "$(reason)" == *"no review has seen"* ]]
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

@test "a branch named like a sibling store keeps its own mark" {
  git -C "$REPO" switch -q -c pushed
  "$GATE" mark "$REPO" s1
  big_commit more
  pre_bash "git push"
  [ "$(decision)" = deny ]
}

@test "a mark of a deleted branch is dropped at the next mark" {
  "$GATE" mark "$REPO" s1
  git -C "$REPO" switch -q main
  git -C "$REPO" branch -q -D feat/x
  "$GATE" mark "$REPO" s1
  [[ "$(ls "$XDG_STATE_HOME/claude-review")" == main@* ]]
  [ "$(ls "$XDG_STATE_HOME/claude-review" | wc -l | tr -d ' ')" = 1 ]
}

@test "a mark on a detached HEAD fails and records nothing" {
  git -C "$REPO" switch -q --detach
  run "$GATE" mark "$REPO" s1
  [ "$status" -ne 0 ]
  [[ "$output" == *"not on a branch: $REPO"* ]]
  [ -z "$(ls -A "$XDG_STATE_HOME/claude-review" 2>/dev/null)" ]
}

@test "a mark in a repo with no working tree fails and records nothing" {
  git clone -q --bare "$REPO" "$TMP/bare.git"
  run "$GATE" mark "$TMP/bare.git" s1
  [ "$status" -ne 0 ]
  [ -z "$(ls -A "$XDG_STATE_HOME/claude-review" 2>/dev/null)" ]
}

@test "a mark on a branch with no commit yet fails and records nothing" {
  git init -q -b main "$TMP/empty"
  run "$GATE" mark "$TMP/empty" s1
  [ "$status" -ne 0 ]
  [ -z "$(ls -A "$XDG_STATE_HOME/claude-review" 2>/dev/null)" ]
}

@test "the same branch name in two repos keeps two marks" {
  git init -q -b main "$TMP/other"
  git -C "$TMP/other" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
  git -C "$REPO" switch -q main
  "$GATE" mark "$REPO" s1
  "$GATE" mark "$TMP/other" s1
  pre_bash "git push"
  [ -z "$output" ]
}

@test "a PR text check is asked again for a reused branch name elsewhere" {
  pre_bash "gh pr create --fill"
  [ "$(decision)" = deny ]
  git init -q -b feat/x "$TMP/other"
  git -C "$TMP/other" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
  pre_bash "gh pr create --fill" "$TMP/other"
  [ "$(decision)" = deny ]
}

@test "commits pulled in after the mark are not counted" {
  with_remote feat/x
  "$GATE" mark "$REPO" s1
  git clone -q -b feat/x "$TMP/remote.git" "$TMP/peer"
  git -C "$TMP/peer" -c user.name=p -c user.email=p@example.com commit -q --allow-empty -m theirs
  git -C "$TMP/peer" push -q origin feat/x
  git -C "$REPO" pull -q --ff-only origin feat/x
  pre_bash "git push"
  [ -z "$output" ]
}

@test "a push naming another branch is judged by that branch" {
  git -C "$REPO" switch -q main
  "$GATE" mark "$REPO" s1
  pre_bash "git push origin feat/x"
  [ "$(decision)" = deny ]
  [[ "$(reason)" == *"on feat/x"* ]]
}

@test "a push that carries no commits passes" {
  pre_bash "git push origin --delete old"
  [ -z "$output" ]
  pre_bash "git push --tags"
  [ -z "$output" ]
}

@test "cd before the push and an env prefix are followed" {
  pre_bash "cd '$REPO' && git push" "$TMP"
  [ "$(decision)" = deny ]
  forget_stops
  pre_bash "GIT_TRACE=0 git push"
  [ "$(decision)" = deny ]
}

@test "only a cd before the push counts, and ~ is expanded" {
  pre_bash "git push origin feat/x && cd /tmp"
  [ "$(decision)" = deny ]
  forget_stops
  pre_bash "cd ~/../repo && git push" "$TMP"
  [ "$(decision)" = deny ]
  forget_stops
  pre_bash "(cd /tmp && ls); git push"
  [ "$(decision)" = deny ]
}

@test "a relative cd or git -C is taken from where the session stands" {
  pre_bash "cd repo && git push" "$TMP"
  [ "$(decision)" = deny ]
  forget_stops
  pre_bash "git -C repo push" "$TMP"
  [ "$(decision)" = deny ]
}

@test "option values and full ref names do not hide the pushed branch" {
  git -C "$REPO" switch -q main
  "$GATE" mark "$REPO" s1
  pre_bash "git push -o ci.skip origin feat/x"
  [ "$(decision)" = deny ]
  [[ "$(reason)" == *"on feat/x"* ]]
  rm -rf "$XDG_STATE_HOME/claude-review-pushed"
  pre_bash "git push origin refs/heads/feat/x"
  [ "$(decision)" = deny ]
  rm -rf "$XDG_STATE_HOME/claude-review-pushed"
  pre_bash "git push origin main feat/x"
  [ "$(decision)" = deny ]
}

@test "a push that passes still lets a PR create on the same line be asked" {
  "$GATE" mark "$REPO" s1
  pre_bash "git push -u origin feat/x && gh pr create --fill"
  [ "$(decision)" = deny ]
  [[ "$(reason)" == *"title and body"* ]]
}

@test "a Stop no longer does anything" {
  "$GATE" mark "$REPO" s1
  git -C "$REPO" commit -q --allow-empty -m more
  run_payload '{"hook_event_name": "Stop", "session_id": "s1", "cwd": "/", "stop_hook_active": false}'
  [ -z "$output" ]
}

@test "install registers the gate before push and PR creation only, and uninstall removes it" {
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

@test "the body of a here-document is text, not a command" {
  pre_bash "cat >steps.md <<'MD'
git push -u origin feat/x
gh pr create --fill
MD"
  [ -z "$output" ]
  forget_stops
  pre_bash "cat <<-EOF >notes.md
	git push -u origin feat/x
	EOF"
  [ -z "$output" ]
  # Two bodies on one line close in order, and what follows them still counts.
  forget_stops
  pre_bash "cat <<A <<\"B\"
git push
A
gh pr create
B
git push -u origin feat/x"
  [ "$(decision)" = deny ]
  [[ "$(reason)" == *"publishes 150 changed lines on feat/x"* ]]
}

@test "a push followed by another command on the same line is still judged" {
  pre_bash "git push; echo done"
  [ "$(decision)" = deny ]
  forget_stops
  pre_bash "git push && gh pr view"
  [ "$(decision)" = deny ]
}

@test "text that only looks like a here-document hides nothing after it" {
  for c in "cat <<END-X >f
git push origin main
END-X
git push -u origin feat/x" "git commit -m \"doc
use cat <<EOF here
\"
git push -u origin feat/x" "echo \$((1<<n))
git push -u origin feat/x"; do
    forget_stops
    pre_bash "$c"
    [ "$(decision)" = deny ]
  done
}

# A comment or an escaped << is not a here-document, so the push after it counts.
@test "a comment or an escaped << does not open a here-document" {
  for c in "# see <<EOF
git push -u origin feat/x
EOF" "echo hi # cat <<EOF
git push -u origin feat/x
EOF" "echo \\<<EOF
git push -u origin feat/x
EOF"; do
    forget_stops
    pre_bash "$c"
    [ "$(decision)" = deny ]
  done
}

# An escaped backslash is a literal one, so the << after it is a real opener
# and the body's push is text, not a command.
@test "an escaped backslash before << still opens a here-document" {
  forget_stops
  pre_bash "cat \\\\<<EOF
git push -u origin feat/x
EOF"
  [ -z "$output" ]
}

@test "a shift is not a here-document, and a closed body is not kept" {
  forget_stops
  pre_bash "echo \$(( (1<<n) + 1 ))
git push -u origin feat/x
n"
  [ "$(decision)" = deny ]
  forget_stops
  pre_bash "cat <<A <<B
git push -u origin feat/x
A
text"
  [ -z "$output" ]
}

# A # inside a quote that runs over several lines is text, so the << after it
# still opens a here-document, and a << inside such a quote opens none.
@test "a quote over several lines decides what is a comment and what is a here-document" {
  forget_stops
  pre_bash "echo \"a
b # c\" <<EOF
git push -u origin feat/x
EOF"
  [ -z "$output" ]
  forget_stops
  pre_bash "gh issue comment 1 --body \"see
<<EOF\"
git push -u origin feat/x
EOF"
  [ "$(decision)" = deny ]
}

# A backslash before a line break joins the two lines with nothing between.
@test "a push continued over a line break is still a push" {
  for c in "git \\
push -u origin feat/x" "git pu\\
sh -u origin feat/x"; do
    forget_stops
    pre_bash "$c"
    [ "$(decision)" = deny ] || { echo "passed: $c"; false; }
  done
  mkdir "$TMP/elsewhere"
  forget_stops
  pre_bash "cd $REPO && \\
  git push -u origin feat/x" "$TMP/elsewhere"
  [ "$(decision)" = deny ]
}

# What the shell runs is a push however its words are quoted, and a
# substitution runs its own command.
@test "a push spelled with quotes or inside a substitution is still a push" {
  for c in "git 'push' -u origin feat/x" "g\"it\" push -u origin feat/x" \
    "echo \"\$(git push -u origin feat/x)\"" "echo \`git push -u origin feat/x\`" \
    "if true; then git push -u origin feat/x; fi"; do
    forget_stops
    pre_bash "$c"
    [ "$(decision)" = deny ] || { echo "passed: $c"; false; }
  done
}

# Text that names a push is not one, wherever its quotes put the blanks.
@test "a push named only in quoted text is not a push" {
  for c in "echo 'git push -u origin feat/x'" "git commit -m \"run git push
later\"" "echo git\\ push"; do
    forget_stops
    pre_bash "$c"
    [ -z "$output" ] || { echo "stopped: $c"; false; }
  done
}

# A refspec, a redirect, an arithmetic loop or an expansion around a push does
# not hide it.
@test "a push with a redirect, a substituted branch or arithmetic before it is still a push" {
  for c in 'git push -u origin "$(git branch --show-current)"' "git push 2>&1" "git push >/dev/null" \
    "for ((i=1; i<=1<<3; i++)); do :; done
git push -u origin feat/x" 'echo ${x:-"}"} ; git push -u origin feat/x ; echo "a"' "((git push -u origin feat/x) )" \
    "echo \$((git push -u origin feat/x) )" 'git pu"sh" -u origin feat/x' "git &>/dev/null push"; do
    forget_stops
    pre_bash "$c"
    [ "$(decision)" = deny ] || { echo "passed: $c"; false; }
  done
  for c in '$r = @(git push -u origin feat/x)' "echo 'x’; git push -u origin feat/x; echo ’y'" \
    'git pu`
sh -u origin feat/x'; do
    forget_stops
    TOOL=PowerShell pre_bash "$(printf "$c")"
    [ "$(decision)" = deny ] || { echo "passed: $c"; false; }
  done
}

# Each git push in a command is judged; a subcommand's own push is not one.
@test "every push in a command is judged, and git stash push is not a push" {
  with_remote main
  pre_bash "git push origin feat/x; git push origin main"
  [ "$(decision)" = deny ]
  forget_stops
  pre_bash "git push origin main && git stash push -m x"
  [ -z "$output" ]
}

# A push behind a command that runs it, or one the gate cannot read through,
# is still judged.
@test "a push behind timeout, sudo, a path or another command is judged" {
  for c in "timeout 60 git push origin feat/x" "command git push origin feat/x" "env git push origin feat/x" \
    "time git push origin feat/x" "nohup git push origin feat/x &" "exec git push origin feat/x" \
    "sudo git push origin feat/x" "/usr/bin/git push origin feat/x" "xargs git push origin feat/x"; do
    forget_stops
    pre_bash "$c"
    [ "$(decision)" = deny ] || { echo "passed: $c"; false; }
  done
}
