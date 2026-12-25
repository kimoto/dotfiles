#!/usr/bin/env bats

# Tests for .claude/hooks/worktree-guard.sh, the PreToolUse hook that refuses a
# worktree made from Bash and sends the agent to EnterWorktree. The hook reads
# Claude Code's tool-call JSON on stdin and answers with a deny decision — or
# with nothing, which lets the call through and must stay the answer for every
# command that only mentions a worktree.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/git_fixture_helpers.sh"
  isolate_git_env
  HOOK="$REPO_ROOT/.claude/hooks/worktree-guard.sh"
}

# Feed one command through the hook the way Claude Code does.
run_hook() {
  run bash -c "printf '%s' \"\$1\" | '$HOOK'" _ "$(jq -cn --arg c "$1" '{tool_input: {command: $c}}')"
}

denied() {
  [ "$status" -eq 0 ]
  [ "$(jq -r '.hookSpecificOutput.permissionDecision' <<<"$output")" = "deny" ]
  [[ "$(jq -r '.hookSpecificOutput.permissionDecisionReason' <<<"$output")" == *EnterWorktree* ]]
}

@test "refuses git worktree add, however it is spelled" {
  for cmd in "git worktree add ../x -b feat/x" \
             "git -C /tmp/repo worktree add /tmp/wt" \
             "git fetch -q origin && git worktree add -q -b chore/x ../x origin/main && cd ../x"; do
    run_hook "$cmd"
    denied
  done
}

@test "refuses the W helper's script, by path or by name" {
  for cmd in "./bin/worktree_new.sh feat/x" \
             "cd \"\$(worktree_new.sh feat/x)\"" \
             "\$HOME/bin/worktree_new.sh fix/y"; do
    run_hook "$cmd"
    denied
  done
}

@test "lets other worktree commands through" {
  for cmd in "git worktree list" "git worktree remove ../x" "git worktree prune"; do
    run_hook "$cmd"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
  done
}

@test "lets a command that only mentions it through" {
  for cmd in "grep -n 'git worktree add' AGENTS.md" \
             "echo \"git worktree add\"" \
             "sed -n 1,40p bin/worktree_new.sh"; do
    run_hook "$cmd"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
  done
}

allowed() {
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "lets a multi-line quoted message that mentions it through" {
  run_hook $'git commit -m "docs: x\n\ngit worktree add ../x is refused, it\'s not for Bash"'
  allowed
  run_hook $'git commit -m \'docs: x\n\ngit worktree add ../x\''
  allowed
}

@test "lets a here-document body that mentions it through" {
  run_hook $'cat > notes.md <<\'EOF\'\nit\'s "x\ngit worktree add ../x\nworktree_new.sh y\nEOF'
  allowed
  run_hook $'cat > notes.md <<-EOF\n\tgit worktree add ../x\n\tEOF\nls'
  allowed
}

@test "lets a commit message passed as a here-document through" {
  run_hook $'git commit -m "$(cat <<\'EOF\'\nsay "hi", it\'s\ngit worktree add ../x $(date)\nEOF\n)"'
  allowed
}

@test "lets a message through in the calls agents send it with" {
  run_hook $'git add -A && git commit -q \\\n  -m "docs: x\n\ngit worktree add ../x" 2>&1 | tee log; git status'
  allowed
  run_hook $'gh pr create --title t --body "$(cat <<\'EOF\'\nit\'s\ngit worktree add ../x\nEOF\n)"'
  allowed
}

@test "refuses a real one between two strings that each hold an apostrophe" {
  run_hook "echo \"it's\" && git worktree add ../x && echo \"it's\""
  denied
}

@test "refuses a real one after a here-document or a long quoted line" {
  for cmd in $'cat <<\'EOF\'\nit\'s "\nEOF\ngit worktree add ../x' \
             $'cat <<EOF && git worktree add ../x\nx\nEOF' \
             $'git commit -m "$(cat <<\'EOF\'\nit\'s\nEOF\n)" && git worktree add ../x' \
             "echo '$(printf '%1500s' '')\"'"$'\ngit worktree add ../x\necho \'"\''; do
    run_hook "$cmd"
    denied
  done
}

# The line-by-line reading refuses each of these, some only by luck. Reading
# quotes across lines must not talk the hook out of it.
@test "refuses whatever could still run, or cannot be told from a mention" {
  wt='git worktree add ../x'
  for cmd in "bash -ce '"$'\n'"$wt'" \
             "\$SHELL -c '"$'\n'"$wt'" \
             "eval '"$'\n'"$wt'" \
             $'. /dev/stdin <<\'EOF\'\n'"$wt"$'\nEOF' \
             $'cat <<\'EOF\' | sudo -u me bash\n'"$wt"$'\nEOF' \
             $'cat <<\'EOF\' |& bash\n'"$wt"$'\nEOF' \
             $'cat <<\'EOF\' |\n'"$wt"$'\nEOF\nbash' \
             $'bash <(cat <<\'EOF\'\n'"$wt"$'\nEOF\n)' \
             $'cat > x <<\'EOF\'\n'"$wt"$'\nEOF\n./x' \
             $'cat > x <<\'EOF\'\n'"$wt"$'\nEOF\n. x' \
             $'cat <<\'EOF\' > >(run)\n'"$wt"$'\nEOF' \
             $'"$run" <<\'EOF\'\n'"$wt"$'\nEOF' \
             $'env $SHELL <<\'EOF\'\n'"$wt"$'\nEOF' \
             $'run /dev/stdin <<\'EOF\'\n'"$wt"$'\nEOF' \
             $'while read -r l; do $l; done <<\'EOF\'\n'"$wt"$'\nEOF' \
             $'echo "$(\n'"$wt"$')"' \
             $'echo "$(cat <<\'EOF\'\nx\nEOF\n'"$wt"$'\n)"' \
             $'echo "a"#b\'\n'"$wt"$'\n#\'' \
             $'echo ${#x} "\n'"$wt"$'\n"' \
             $'# it\'s\n'"$wt"$'\n# it\'s' \
             $'# <<EOF\n'"$wt"$'\ncat <<EOF\nEOF' \
             $'let x=1<<2\n'"$wt"$'\n2' \
             $'echo $((1<<y ))\n'"$wt"$'\ny' \
             $'x[1<<2]=1\n'"$wt"$'\n2' \
             $'echo $\'\\\'\'\n'"$wt"$'\necho \'\\\'' \
             $'cat <<EOF \\\n && '"$wt"$'\nEOF\ntrue' \
             $'cat <<EOF\na\\\nEOF\n"\nEOF\n'"$wt"$'\ncat <<\'X\'\n"\nX' \
             $'cat <<EOF-1\nx\nEOF-1\n'"$wt"$'\nEOF' \
             $'cat <<EOF\n$('"$wt"$')\nEOF' \
             $'cat <<EOF\n\\$('"$wt"$')\nEOF' \
             $'cat <<EOF\n'"$wt" \
             $'echo "\n'"$wt" \
             $'sudo -s <<\'EOF\'\n'"$wt"$'\nEOF' \
             "env -S '"$'\n'"$wt'" \
             "git submodule foreach '"$'\n'"$wt'" \
             "git -c alias.x='!"$'\n'"$wt' x" \
             $'cat > /tmp/r <<\'EOF\'\n'"$wt"$'\nEOF\n/tmp/r' \
             $'cat > Makefile <<\'EOF\'\na:\n\t'"$wt"$'\nEOF\nmake' \
             $'echo hi \\\n| sudo -s <<\'EOF\'\n'"$wt"$'\nEOF' \
             "c='"$'\n'"$wt'"$'\nif true; then $c; fi' \
             $'mapfile -t a <<\'EOF\'\n'"$wt"$'\nEOF\nfor l in "${a[@]}"; do $l; done'; do
    run_hook "$cmd"
    denied || { echo "allowed: $cmd"; return 1; }
  done
}

@test "falls back to the line-by-line reading when awk fails" {
  mkdir "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/sh\nexit 1\n' >"$BATS_TEST_TMPDIR/bin/awk"
  chmod +x "$BATS_TEST_TMPDIR/bin/awk"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run_hook "git worktree add ../x"
  denied
}

@test "survives a payload with no command at all" {
  run bash -c "printf '%s' '{}' | '$HOOK'"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}
