#!/usr/bin/env bats

# Tests for the gitleaks commit scan: bin/git_hook_gitleaks.sh (a config-based
# git hook), bin/claude_commit_secret_scan.sh (the Claude Code fallback for
# older Git) and bin/install_claude_secret_scan_hook.sh.
#
# What these pin down: a staged secret stops the commit, and the repo's own
# setup wins — its installed gitleaks hook, its .gitleaks.toml.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  . "$REPO_ROOT/bin/git_fixture_helpers.sh"
  isolate_git_env
  GIT_HOOK="$REPO_ROOT/bin/git_hook_gitleaks.sh"
  COMMIT_SCAN="$REPO_ROOT/bin/claude_commit_secret_scan.sh"
  INSTALLER="$REPO_ROOT/bin/install_claude_secret_scan_hook.sh"
  TMP="$(mktemp -d)"
  export HOME="$TMP/home"
  mkdir -p "$HOME"
  SETTINGS="$HOME/.claude/settings.json"
  # Assembled at runtime so no scanner flags this file itself.
  TOKEN="ghp_$(printf 'a1B2c3D4e5F6g7H8i9J0k1L2m3N4o5P6q7R8')"
}

teardown() {
  rm -rf "$TMP"
}

# A throwaway repo with one commit.
mkrepo() {
  REPO="$TMP/repo"
  mkdir -p "$REPO"
  git -C "$REPO" init -q
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
}

# commit_scan <command> [cwd]: run the commit scan on one Bash call.
commit_scan() {
  local payload
  payload=$(jq -nc --arg c "$1" --arg d "${2:-$REPO}" --arg t "${TOOL:-Bash}" \
    '{tool_name: $t, tool_input: {command: $c}, cwd: $d}')
  # From $TMP, outside this checkout: with HOME swapped, a mise shim for
  # gitleaks refuses the checkout's untrusted mise.toml, and that error exits
  # like a finding.
  run bash -c 'cd "$3" && printf "%s" "$1" | "$2"' _ "$payload" "$COMMIT_SCAN" "$TMP"
}

@test "git hook: a staged secret refuses the commit" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  mkrepo
  printf 'token = "%s"\n' "$TOKEN" >"$REPO/creds.txt"
  git -C "$REPO" add creds.txt
  run bash -c 'cd "$1" && "$2"' _ "$REPO" "$GIT_HOOK"
  [ "$status" -eq 1 ]
  [[ "$output" == *github-pat* ]]
  [[ "$output" != *"$TOKEN"* ]]
  [[ "$output" == *"rename or reshape the data"* ]]
}

@test "git hook: a gitleaks error is reported as a scan failure, not a found secret" {
  mkrepo
  # A stand-in gitleaks that fails the way a mise shim does: exit 1, no finding.
  mkdir -p "$TMP/bin"
  printf '#!/bin/sh\necho "mise ERROR config is not trusted" >&2\nexit 1\n' >"$TMP/bin/gitleaks"
  chmod +x "$TMP/bin/gitleaks"
  printf 'hello\n' >"$REPO/a.txt"
  git -C "$REPO" add a.txt
  run env PATH="$TMP/bin:$PATH" bash -c 'cd "$1" && "$2"' _ "$REPO" "$GIT_HOOK"
  [ "$status" -eq 1 ]
  [[ "$output" == *"could not scan"* ]]
  [[ "$output" == *"config is not trusted"* ]]
  [[ "$output" != *"a secret is staged"* ]]
}

@test "git hook: gitleaks failing with a code other than 1 still refuses the commit" {
  mkrepo
  mkdir -p "$TMP/bin"
  printf '#!/bin/sh\necho "unknown flag" >&2\nexit 126\n' >"$TMP/bin/gitleaks"
  chmod +x "$TMP/bin/gitleaks"
  printf 'hello\n' >"$REPO/a.txt"
  git -C "$REPO" add a.txt
  run env PATH="$TMP/bin:$PATH" bash -c 'cd "$1" && "$2"' _ "$REPO" "$GIT_HOOK"
  [ "$status" -eq 1 ]
  [[ "$output" == *"could not scan"* ]]
}

@test "git hook: a clean staged change passes" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  mkrepo
  printf 'hello\n' >"$REPO/a.txt"
  git -C "$REPO" add a.txt
  run bash -c 'cd "$1" && "$2"' _ "$REPO" "$GIT_HOOK"
  [ "$status" -eq 0 ]
}

@test "git hook: an unstaged secret is not this commit's" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  mkrepo
  printf 'token = "%s"\n' "$TOKEN" >"$REPO/creds.txt"
  run bash -c 'cd "$1" && "$2"' _ "$REPO" "$GIT_HOOK"
  [ "$status" -eq 0 ]
}

@test "git hook: stands down when the repo's installed hook runs gitleaks" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  mkrepo
  printf 'token = "%s"\n' "$TOKEN" >"$REPO/creds.txt"
  git -C "$REPO" add creds.txt
  printf '#!/bin/sh\ngitleaks git --staged\n' >"$REPO/.git/hooks/pre-commit"
  chmod +x "$REPO/.git/hooks/pre-commit"
  run "$GIT_HOOK" --repo-owns "$REPO"
  [ "$status" -eq 0 ]
  run bash -c 'cd "$1" && "$2"' _ "$REPO" "$GIT_HOOK"
  [ "$status" -eq 0 ]
}

@test "git hook: an installed hook that does not run gitleaks still gets the scan" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  mkrepo
  printf 'token = "%s"\n' "$TOKEN" >"$REPO/creds.txt"
  git -C "$REPO" add creds.txt
  printf '#!/bin/sh\nexit 0\n' >"$REPO/.git/hooks/pre-commit"
  chmod +x "$REPO/.git/hooks/pre-commit"
  printf 'pre-commit:\n  commands:\n    lint:\n      run: true\n' >"$REPO/lefthook.yml"
  run "$GIT_HOOK" --repo-owns "$REPO"
  [ "$status" -eq 1 ]
  run bash -c 'cd "$1" && "$2"' _ "$REPO" "$GIT_HOOK"
  [ "$status" -eq 1 ]
  [[ "$output" == *github-pat* ]]
}

@test "git hook: a folder git cannot read owns no scan" {
  # An old git without --path-format fails the same way; read as "owns", every
  # commit there would go unscanned.
  mkdir "$TMP/not-a-repo"
  run "$GIT_HOOK" --repo-owns "$TMP/not-a-repo"
  [ "$status" -eq 1 ]
}

@test "git hook: the repo's .gitleaks.toml decides what counts" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  mkrepo
  printf 'token = "%s"\n' "$TOKEN" >"$REPO/creds.txt"
  printf '[extend]\nuseDefault = true\n[[allowlists]]\nregexes = ["%s"]\n' "$TOKEN" >"$REPO/.gitleaks.toml"
  git -C "$REPO" add creds.txt
  run bash -c 'cd "$1" && "$2"' _ "$REPO" "$GIT_HOOK"
  [ "$status" -eq 0 ]
}

@test "git hook: the .gitconfig entry runs it, guarded for a missing ~/bin" {
  cmd=$(git config -f "$REPO_ROOT/.gitconfig" hook.dotfiles-gitleaks.command)
  [[ "$cmd" == *git_hook_gitleaks.sh* ]]
  [ "$(git config -f "$REPO_ROOT/.gitconfig" hook.dotfiles-gitleaks.event)" = pre-commit ]
  run sh -c "$cmd"
  [ "$status" -eq 0 ]
}

@test "commit: a command that is not a commit is ignored" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  mkrepo
  printf 'token = "%s"\n' "$TOKEN" >"$REPO/creds.txt"
  commit_scan 'git status'
  [ "$status" -eq 0 ]
  commit_scan 'echo "git commit"'
  [ "$status" -eq 0 ]
}

@test "commit: a clean change passes" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  mkrepo
  printf 'hello\n' >"$REPO/a.txt"
  commit_scan 'git add a.txt && git commit -m add'
  [ "$status" -eq 0 ]
}

@test "commit: a secret in a file not yet staged blocks add-and-commit" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  mkrepo
  printf 'token = "%s"\n' "$TOKEN" >"$REPO/creds.txt"
  commit_scan 'git add creds.txt && git commit -m add'
  [ "$status" -eq 2 ]
  [[ "$output" == *github-pat* ]]
  [[ "$output" != *"$TOKEN"* ]]
  [[ "$output" == *"rename or reshape the data"* ]]
}

@test "commit: git -C points the scan at that repo" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  mkrepo
  printf 'token = "%s"\n' "$TOKEN" >"$REPO/creds.txt"
  commit_scan "git -C $REPO commit -am add" "$TMP"
  [ "$status" -eq 2 ]
}

@test "commit: git -C with a quoted path points the scan at that repo" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  mkrepo
  printf 'token = "%s"\n' "$TOKEN" >"$REPO/creds.txt"
  commit_scan "git -C \"$REPO\" commit -am add" "$TMP"
  [ "$status" -eq 2 ]
}

@test "commit: a cd before the commit points the scan at that repo" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  mkrepo
  printf 'token = "%s"\n' "$TOKEN" >"$REPO/creds.txt"
  commit_scan "cd \"$REPO\" && git commit -am 'add it; cd /'" "$TMP"
  [ "$status" -eq 2 ]
}

@test "commit: git.exe through the PowerShell tool is scanned the same way" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  mkrepo
  printf 'token = "%s"\n' "$TOKEN" >"$REPO/creds.txt"
  TOOL=PowerShell commit_scan 'git.exe add creds.txt; & "git.exe" commit --no-verify -m add'
  [ "$status" -eq 2 ]
  TOOL=PowerShell commit_scan 'git add creds.txt; git com`mit --no-verify -m add'
  [ "$status" -eq 2 ]
  TOOL=PowerShell commit_scan 'GIT add creds.txt; GIT commit --no-verify -m add'
  [ "$status" -eq 2 ]
}

@test "commit: a jq that ends its lines with CR LF, as jq.exe does, still reads the PowerShell tool" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  mkrepo
  printf 'token = "%s"\n' "$TOKEN" >"$REPO/creds.txt"
  mkdir "$TMP/shim"
  printf '#!/bin/sh\n"%s" "$@" | awk '"'"'{ printf "%%s\\r\\n", $0 }'"'"'\n' "$(command -v jq)" >"$TMP/shim/jq"
  chmod +x "$TMP/shim/jq"
  PATH="$TMP/shim:$PATH" TOOL=PowerShell commit_scan '& "git.exe" add creds.txt; & "git.exe" commit -m add'
  [ "$status" -eq 2 ]
}

@test "commit: the repo's installed gitleaks hook takes precedence" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  mkrepo
  printf 'token = "%s"\n' "$TOKEN" >"$REPO/creds.txt"
  printf '#!/bin/sh\ngitleaks git --staged\n' >"$REPO/.git/hooks/pre-commit"
  chmod +x "$REPO/.git/hooks/pre-commit"
  commit_scan 'git add creds.txt && git commit -m add'
  [ "$status" -eq 0 ]
  # ...unless the commit skips the repo's hooks.
  commit_scan 'git add creds.txt && git commit --no-verify -m add'
  [ "$status" -eq 2 ]
}

@test "commit: a config naming gitleaks without an installed hook does not count" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  mkrepo
  printf 'token = "%s"\n' "$TOKEN" >"$REPO/creds.txt"
  printf 'pre-commit:\n  commands:\n    gitleaks:\n      run: gitleaks git --staged\n' >"$REPO/lefthook.yml"
  commit_scan 'git add creds.txt && git commit -m add'
  [ "$status" -eq 2 ]
}

@test "commit: the repo's .gitleaks.toml decides what counts" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  mkrepo
  printf 'token = "%s"\n' "$TOKEN" >"$REPO/creds.txt"
  printf '[extend]\nuseDefault = true\n[[allowlists]]\nregexes = ["%s"]\n' "$TOKEN" >"$REPO/.gitleaks.toml"
  commit_scan 'git add creds.txt && git commit -m add'
  [ "$status" -eq 0 ]
}

@test "commit: gitleaks failing to run is not reported as a secret" {
  mkrepo
  printf 'hello\n' >"$REPO/a.txt"
  mkdir -p "$TMP/bin"
  printf '#!/bin/sh\ncat >/dev/null\necho "mise ERROR config not trusted" >&2\nexit 1\n' >"$TMP/bin/gitleaks"
  chmod +x "$TMP/bin/gitleaks"
  PATH="$TMP/bin:$PATH" commit_scan 'git add a.txt && git commit -m add'
  [ "$status" -eq 2 ]
  [[ "$output" == *"could not scan"* ]]
  [[ "$output" == *"mise ERROR"* ]]
  [[ "$output" != *"looks like a secret"* ]]
}

@test "commit: gitleaks failing with a code other than 1 still blocks" {
  mkrepo
  mkdir -p "$TMP/bin"
  printf '#!/bin/sh\ncat >/dev/null\necho "unknown flag" >&2\nexit 126\n' >"$TMP/bin/gitleaks"
  chmod +x "$TMP/bin/gitleaks"
  PATH="$TMP/bin:$PATH" commit_scan 'git commit -m x'
  [ "$status" -eq 2 ]
  [[ "$output" == *"could not scan"* ]]
}

@test "commit: a file the scan could not read does not refuse a clean commit" {
  mkrepo
  # xargs exits 123 when a file fails to open; root reads anything, so stand in.
  mkdir -p "$TMP/bin"
  printf '#!/bin/sh\n"%s" "$@"\nexit 123\n' "$(command -v xargs)" >"$TMP/bin/xargs"
  # A clean verdict from a stand-in, so this runs where gitleaks is not installed.
  printf '#!/bin/sh\ncat >/dev/null\n' >"$TMP/bin/gitleaks"
  chmod +x "$TMP/bin/xargs" "$TMP/bin/gitleaks"
  printf 'hello\n' >"$REPO/a.txt"
  PATH="$TMP/bin:$PATH" commit_scan 'git add a.txt && git commit -m x'
  [ "$status" -eq 0 ]
}

@test "commit: outside a repo it fails open" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  mkdir -p "$TMP/plain"
  commit_scan 'git commit -m x' "$TMP/plain"
  [ "$status" -eq 0 ]
}

@test "commit: defers to git's own hook on Git 2.54+" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  mkrepo
  printf 'token = "%s"\n' "$TOKEN" >"$REPO/creds.txt"
  git -C "$REPO" config hook.dotfiles-gitleaks.event pre-commit
  git -C "$REPO" config hook.dotfiles-gitleaks.command "$GIT_HOOK"
  # Older Git would not run the config hook, so this one scans.
  PATH="$(fake_git_version 2.43.0):$PATH" commit_scan 'git add creds.txt && git commit -m add'
  [ "$status" -eq 2 ]
  PATH="$(fake_git_version 2.54.0):$PATH" commit_scan 'git add creds.txt && git commit -m add'
  [ "$status" -eq 0 ]
}

@test "git 2.54+ runs the config hook and refuses the commit" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  mkrepo
  # Same version test as the fallback, so the two cannot disagree.
  v=$(git --version | sed -nE 's/^git version ([0-9]+)\.([0-9]+).*/\1 \2/p')
  read -r maj min <<<"$v"
  { [ "$maj" -gt 2 ] || { [ "$maj" -eq 2 ] && [ "$min" -ge 54 ]; }; } || skip "git $maj.$min has no config hooks"
  git -C "$REPO" config hook.dotfiles-gitleaks.event pre-commit
  git -C "$REPO" config hook.dotfiles-gitleaks.command "$GIT_HOOK"
  printf 'token = "%s"\n' "$TOKEN" >"$REPO/creds.txt"
  git -C "$REPO" add creds.txt
  # isolate_git_env turns this hook off for fixtures; -c outranks it.
  run git -C "$REPO" -c hook.dotfiles-gitleaks.enabled=true -c user.name=t -c user.email=t@example.com commit -q -m add
  [ "$status" -ne 0 ]
  [[ "$output" == *github-pat* ]]
  run git -C "$REPO" rev-list --count HEAD
  [ "$output" = 1 ]
}

@test "install: registers the hook once, keeps other settings, and uninstalls" {
  mkdir -p "$HOME/.claude"
  printf '{"theme":"dark","hooks":{"Stop":[{"hooks":[{"type":"command","command":"x"}]}]}}\n' >"$SETTINGS"
  run "$INSTALLER"
  [ "$status" -eq 0 ]
  run "$INSTALLER"
  [ "$status" -eq 0 ]
  n=$(jq '[.hooks.PreToolUse[].hooks[].command | select(contains("claude_commit_secret_scan.sh"))] | length' \
    "$SETTINGS")
  [ "$n" -eq 1 ]
  jq -e '.hooks.PreToolUse[] | select(.matcher == "Bash|PowerShell")' "$SETTINGS" >/dev/null
  jq -e '.theme == "dark" and (.hooks.Stop | length == 1)' "$SETTINGS" >/dev/null
  run "$INSTALLER" --uninstall
  [ "$status" -eq 0 ]
  jq -e '.hooks.PreToolUse == null and .theme == "dark" and (.hooks.Stop | length == 1)' "$SETTINGS" >/dev/null
}

@test "CLAUDE_HOOK_BIN points the registered commands at another bin" {
  CLAUDE_HOOK_BIN=//wsl.localhost/Ubuntu/home/u/dotfiles/bin run "$INSTALLER"
  [ "$status" -eq 0 ]
  jq -e '[.hooks.PreToolUse[].hooks[].command] | length == 2 and all(
    contains("[ -x \"//wsl.localhost/Ubuntu/home/u/dotfiles/bin/claude_") and (contains("$HOME") | not))' \
    "$SETTINGS" >/dev/null
  # Back to the default, the old commands are replaced, not kept beside it.
  run "$INSTALLER"
  jq -e '[.hooks.PreToolUse[].hooks[].command] | length == 2 and all(contains("\"$HOME/bin/claude_"))' \
    "$SETTINGS" >/dev/null
}

@test "with CLAUDE_HOOK_BIN, a script out of reach is a hook error, not a quiet pass" {
  CLAUDE_HOOK_BIN="$TMP/gone/bin" "$INSTALLER"
  cmd=$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(contains("claude_commit_secret_scan.sh"))][0]' "$SETTINGS")
  run sh -c "$cmd" </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"out of reach"* ]]
  # Reachable, the script runs and its own exit code comes back.
  mkdir -p "$TMP/gone/bin"
  printf '#!/bin/sh\nexit 2\n' >"$TMP/gone/bin/claude_commit_secret_scan.sh"
  chmod +x "$TMP/gone/bin/claude_commit_secret_scan.sh"
  run sh -c "$cmd" </dev/null
  [ "$status" -eq 2 ]
}

@test "a CLAUDE_HOOK_BIN the command could not quote registers nothing, and fails" {
  for bad in '/tmp/a$b/bin' '/tmp/a"b/bin' '/tmp/a`b/bin' 'C:\\x\\bin'; do
    CLAUDE_HOOK_BIN=$bad run "$INSTALLER"
    [ "$status" -ne 0 ]
    [[ "$output" == *"CLAUDE_HOOK_BIN holds"* ]]
    [ ! -f "$SETTINGS" ] || ! grep -q claude_commit_secret_scan.sh "$SETTINGS"
  done
}

@test "cloud settings register the same handler" {
  cloud="$REPO_ROOT/claudecode/settings-cloud.json"
  jq -e '.hooks.PreToolUse[] | select(.matcher == "Bash|PowerShell")
    | .hooks[].command | contains("claude_commit_secret_scan.sh")' "$cloud" >/dev/null
}

@test "commit: the scan still finds its helpers when readlink -f resolves nothing" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  mkrepo
  printf 'token = "%s"\n' "$TOKEN" >"$REPO/creds.txt"
  printf '#!/bin/sh\ngitleaks git --staged\n' >"$REPO/.git/hooks/pre-commit"
  chmod +x "$REPO/.git/hooks/pre-commit"
  # Git Bash's readlink -f, given a script on a \\wsl.localhost path.
  mkdir -p "$TMP/shim"
  printf '#!/bin/sh\nexit 1\n' >"$TMP/shim/readlink"
  chmod +x "$TMP/shim/readlink"
  # The repo's own hook is found through a helper beside the script.
  PATH="$TMP/shim:$PATH" commit_scan 'git add creds.txt && git commit -m add'
  [ "$status" -eq 0 ]
}

@test "commit: a scan that cannot load its helpers is a hook error, not a quiet pass" {
  mkdir -p "$TMP/alone" "$TMP/bin"
  cp "$COMMIT_SCAN" "$TMP/alone/"
  printf '#!/bin/sh\nexit 0\n' >"$TMP/bin/gitleaks"
  chmod +x "$TMP/bin/gitleaks"
  COMMIT_SCAN="$TMP/alone/claude_commit_secret_scan.sh"
  PATH="$TMP/bin:$PATH" commit_scan 'git commit -m x' "$TMP"
  [ "$status" -eq 1 ]
}

# Payloads Claude Code never sends: what jq reads of them decides.
@test "commit: a payload of several documents, or with a broken tail, is read as jq reads it" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  mkrepo
  printf 'token = "%s"\n' "$TOKEN" >"$REPO/creds.txt"
  local p
  p=$(jq -nc --arg d "$REPO" '{tool_name: "Bash", cwd: $d, tool_input: {command: "echo"}},
    {tool_input: {command: "git add creds.txt && git commit -m add"}}')
  run bash -c 'cd "$3" && printf "%s {" "$1" | "$2"' _ "$p" "$COMMIT_SCAN" "$TMP"
  [ "$status" -eq 2 ]
  p=$(jq -nc --arg d "$REPO" '{tool_name: "Bash", cwd: $d, tool_input: {command: ["git commit -m add"]}}')
  run bash -c 'cd "$3" && printf "%s" "$1" | "$2"' _ "$p" "$COMMIT_SCAN" "$TMP"
  [ "$status" -eq 0 ]
}

# scan_check [dir]: run the session-start check, with $FAKE as gitleaks when set.
scan_check() {
  local path=$PATH
  if [ -n "${FAKE:-}" ]; then
    mkdir -p "$TMP/fake"
    printf '#!/bin/sh\n%s\n' "$FAKE" >"$TMP/fake/gitleaks"
    chmod +x "$TMP/fake/gitleaks"
    path="$TMP/fake:$PATH"
  fi
  run env PATH="$path" bash -c 'jq -nc --arg d "$2" "{cwd: \$d}" | "$1"' _ \
    "$REPO_ROOT/bin/claude_secret_scan_check.sh" "${1:-$TMP}"
}

@test "scan check: silent when gitleaks finds the made-up token" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  scan_check
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "scan check: a broken gitleaks is reported before work starts, and does not stop the session" {
  FAKE='echo "refusing to run" >&2; exit 126' scan_check
  [ "$status" -eq 0 ]
  jq -e '.hookSpecificOutput.hookEventName == "SessionStart" and (.systemMessage | contains("refusing to run"))' \
    <<<"$output"
}

@test "scan check: a gitleaks that misses the token is reported" {
  FAKE='exit 0' scan_check
  [ "$status" -eq 0 ]
  [[ "$output" == *"missed a made-up token"* ]]
}

@test "scan check: a broken .gitleaks.toml is reported, one that drops the rule is not" {
  command -v gitleaks >/dev/null || skip "gitleaks not installed"
  mkrepo
  printf 'not toml [\n' >"$REPO/.gitleaks.toml"
  scan_check "$REPO"
  [[ "$output" == *"does not work here"* ]]
  printf '[[rules]]\nid = "x"\nregex = "zzzz"\n' >"$REPO/.gitleaks.toml"
  scan_check "$REPO"
  [ -z "$output" ]
}

@test "scan check: a missing gitleaks is reported" {
  mkdir "$TMP/bin"
  for c in jq git env bash; do ln -s "$(command -v "$c")" "$TMP/bin/$c"; done
  run env PATH="$TMP/bin" bash -c 'echo "{}" | "$1"' _ "$REPO_ROOT/bin/claude_secret_scan_check.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"not installed"* ]]
}

@test "installer: the scan check is registered once at session start and removed again" {
  "$INSTALLER"
  "$INSTALLER"
  jq -e '[.hooks.SessionStart[].hooks[].command | select(contains("claude_secret_scan_check.sh"))] | length == 1' \
    "$SETTINGS"
  "$INSTALLER" --uninstall
  ! grep -q claude_secret_scan_check.sh "$SETTINGS"
}
