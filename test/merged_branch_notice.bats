#!/usr/bin/env bats

# Behavioural tests for .claude/hooks/merged-branch-notice.sh, the SessionStart
# hook that tells the agent a merged branch is still checked out.
#
# The hook must never change the checkout: other sessions may be working in it.
# Each test runs the real hook against a throwaway git repo wired to a local
# bare "remote" (no network) and a stub `gh` on PATH whose answer is driven by
# $FAKE_PR_JSON, put through the --jq filter the hook asks for. Hook output goes to stdout, folded into $output by bats.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/git_fixture_helpers.sh"
  isolate_git_env
  HOOK="$REPO_ROOT/.claude/hooks/merged-branch-notice.sh"
  TMP="$(mktemp -d)"

  # Stub gh: answers from $FAKE_PR_JSON, or fails (no PR) when it is empty.
  mkdir -p "$TMP/bin"
  cat >"$TMP/bin/gh" <<'EOF'
#!/bin/bash
[ -n "${FAKE_PR_JSON:-}" ] || exit 1
while [ "$1" != --jq ]; do shift; done
jq -r "$2" <<<"$FAKE_PR_JSON"
EOF
  chmod +x "$TMP/bin/gh"
  export PATH="$TMP/bin:$PATH"

  # A bare remote with main at commit A, plus a feature branch carrying one
  # commit; the remote's main is advanced to that commit to mimic a merged PR.
  REPO="$TMP/repo"
  git init -q --bare "$TMP/remote.git"
  git -c init.defaultBranch=main clone -q "$TMP/remote.git" "$REPO"
  git -C "$REPO" config user.email test@example.com
  git -C "$REPO" config user.name "Test"
  echo a >"$REPO/file.txt"
  git -C "$REPO" add -A
  git -C "$REPO" commit -qm "feat: seed"
  git -C "$REPO" branch -M main          # empty-clone default may not be 'main'
  git -C "$REPO" push -q -u origin main

  export CLAUDE_PROJECT_DIR="$REPO"
}

teardown() {
  rm -rf "$TMP"
}

# Put $REPO on a clean feature branch whose work is already on the remote's main
# (the merged-PR state): local main stays behind, so a later pull fast-forwards.
on_merged_feature_branch() {
  git -C "$REPO" switch -q -c feature
  echo work >>"$REPO/file.txt"
  git -C "$REPO" commit -qam "feat: work"
  git -C "$REPO" push -q -u origin feature
  git -C "$REPO" push -q origin feature:main   # advance remote main -> merged
}

# pr_json <state>: PR #1, whose last commit is the one `feature` points at now.
pr_json() {
  jq -cn --arg state "$1" --arg head "$(git -C "$REPO" rev-parse feature)" \
    '{number: 1, state: $state, headRefOid: $head}'
}

# Everything a session sharing the checkout would notice moving under it.
snapshot() {
  git -C "$REPO" rev-parse HEAD
  git -C "$REPO" branch --show-current
  git -C "$REPO" for-each-ref --format='%(refname) %(objectname)' refs/heads
}

@test "merged PR in the main checkout: tells the agent, never touches the checkout" {
  on_merged_feature_branch
  before=$(snapshot)
  FAKE_PR_JSON="$(pr_json MERGED)" run "$HOOK"
  [ "$status" -eq 0 ]
  [[ "$output" == *"git switch main"* ]]
  [[ "$output" == *"git branch -d feature"* ]]
  [ "$(snapshot)" = "$before" ]
}

@test "open PR: silent and stays on the branch" {
  on_merged_feature_branch
  FAKE_PR_JSON="$(pr_json OPEN)" run "$HOOK"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(git -C "$REPO" branch --show-current)" = "feature" ]
}

@test "already on main: silent no-op" {
  on_merged_feature_branch
  git -C "$REPO" switch -q main
  FAKE_PR_JSON="$(pr_json MERGED)" run "$HOOK"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "no PR for the branch: silent" {
  git -C "$REPO" switch -q -c feature
  FAKE_PR_JSON="" run "$HOOK"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(git -C "$REPO" branch --show-current)" = "feature" ]
}

@test "merged PR in a linked worktree: points at worktree removal, changes nothing" {
  on_merged_feature_branch
  WT="$TMP/wt"
  git -C "$REPO" switch -q -c other
  git -C "$REPO" worktree add -q "$WT" feature
  CLAUDE_PROJECT_DIR="$WT" FAKE_PR_JSON="$(pr_json MERGED)" run "$HOOK"
  [ "$status" -eq 0 ]
  [[ "$output" == *"git worktree remove"* ]]
  [ "$(git -C "$WT" branch --show-current)" = "feature" ]
  git -C "$REPO" rev-parse --verify feature   # branch survives
}

@test "new work on top of the merged commits: silent" {
  on_merged_feature_branch
  merged=$(pr_json MERGED)
  git -C "$REPO" commit -q --allow-empty -m "feat: more"
  FAKE_PR_JSON="$merged" run "$HOOK"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a new branch that reuses a merged branch's name: silent" {
  on_merged_feature_branch
  merged=$(pr_json MERGED)
  git -C "$REPO" switch -q main
  git -C "$REPO" branch -q -D feature
  git -C "$REPO" switch -q -c feature
  git -C "$REPO" commit -q --allow-empty -m "feat: unrelated"
  FAKE_PR_JSON="$merged" run "$HOOK"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a PR head this clone never fetched: silent" {
  on_merged_feature_branch
  merged=$(jq -c '.headRefOid = "1234567890123456789012345678901234567890"' <<<"$(pr_json MERGED)")
  FAKE_PR_JSON="$merged" run "$HOOK"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "local branch behind the merged PR's last commit: still tells the agent" {
  on_merged_feature_branch
  git -C "$REPO" commit -q --allow-empty -m "feat: pushed from elsewhere"
  merged=$(pr_json MERGED)
  git -C "$REPO" reset -q --hard HEAD~1
  FAKE_PR_JSON="$merged" run "$HOOK"
  [ "$status" -eq 0 ]
  [[ "$output" == *"git branch -d feature"* ]]
}

@test "session started in a worktree's subfolder: names its root, quoted" {
  on_merged_feature_branch
  WT="$(cd "$TMP" && pwd -P)/my wt"
  git -C "$REPO" switch -q -c other
  git -C "$REPO" worktree add -q "$WT" feature
  mkdir "$WT/sub"
  CLAUDE_PROJECT_DIR="$WT/sub" FAKE_PR_JSON="$(pr_json MERGED)" run "$HOOK"
  [ "$status" -eq 0 ]
  # Run what it printed: only a quoted root path removes the worktree.
  command="git worktree remove ${output#*git worktree remove }"
  (cd "$REPO" && eval "$command")
  [ ! -e "$WT" ]
}

@test "a branch name with shell characters is quoted in both messages" {
  name="fix/it's&x"
  git -C "$REPO" switch -q -c "$name"
  json=$(jq -cn --arg head "$(git -C "$REPO" rev-parse HEAD)" '{number: 1, state: "MERGED", headRefOid: $head}')
  FAKE_PR_JSON="$json" run "$HOOK"
  [[ "$output" == *"git branch -d $(printf '%q' "$name")."* ]]

  git -C "$REPO" switch -q main
  git -C "$REPO" worktree add -q "$TMP/wt" "$name"
  CLAUDE_PROJECT_DIR="$TMP/wt" FAKE_PR_JSON="$json" run "$HOOK"
  [[ "$output" == *"git branch -d $(printf '%q' "$name")" ]]
}
