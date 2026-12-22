#!/usr/bin/env bats

# Guards bin/git_fixture_helpers.sh, the isolation every fixture that builds a
# throwaway git repo depends on. Under lefthook's pre-commit (and `git bisect
# run`, `git rebase --exec`) the suite inherits GIT_DIR from the hook, and
# GIT_DIR outranks both `-C` and the cwd — so an un-isolated fixture commits
# into the developer's own checkout. Like the tmux e2e helpers, the second test
# keeps that from being re-learned one fixture at a time.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/git_fixture_helpers.sh"
  isolate_git_env
  TMP="$(mktemp -d)"

  # Stands in for the checkout the suite is being run from.
  OUTER="$TMP/outer"
  git init -q -b main "$OUTER"
  git -C "$OUTER" config user.email t@t.test
  git -C "$OUTER" config user.name test
  git -C "$OUTER" config commit.gpgsign false
  git -C "$OUTER" commit -q --allow-empty -m "chore: root"
}

teardown() {
  rm -rf "$TMP"
}

@test "isolate_git_env keeps a fixture's commits out of the inherited repo" {
  before="$(git -C "$OUTER" rev-parse HEAD)"

  export GIT_DIR="$OUTER/.git"
  isolate_git_env

  FIXTURE="$TMP/fixture"
  git init -q -b main "$FIXTURE"
  git -C "$FIXTURE" config user.email t@t.test
  git -C "$FIXTURE" config user.name test
  git -C "$FIXTURE" config commit.gpgsign false
  git -C "$FIXTURE" commit -q --allow-empty -m "feat: fixture"

  [ "$(git -C "$OUTER" rev-parse HEAD)" = "$before" ]
  [ "$(git -C "$FIXTURE" log --oneline | wc -l | tr -d ' ')" = "1" ]
}

@test "isolate_git_env turns off commit signing the fixture host may not be able to do" {
  # ~/.gitconfig sets commit.gpgsign = true and .gitconfig.default_user names a
  # signing key, and mklink.sh symlinks both into $HOME — so on any machine
  # without that secret key in its keyring (a fresh Linux box, a CI runner)
  # every fixture commit dies with "gpg failed to sign the data". Force-failing
  # both gpg.program and gpg.ssh.program covers a host on either signing
  # format — a Claude Code cloud container's ~/.gitconfig sets gpg.format=ssh
  # with a working gpg.ssh.program, which ignores gpg.program entirely.
  FIXTURE="$TMP/signing"
  git init -q -b main "$FIXTURE"
  git -C "$FIXTURE" config user.email t@t.test
  git -C "$FIXTURE" config user.name test
  git -C "$FIXTURE" config commit.gpgsign true
  git -C "$FIXTURE" config gpg.program false
  git -C "$FIXTURE" config gpg.ssh.program false

  # Red without the helper: local config alone still forces a signature.
  unset GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0 GIT_CONFIG_KEY_1 GIT_CONFIG_VALUE_1
  run git -C "$FIXTURE" commit -q --allow-empty -m "feat: signed"
  [ "$status" -ne 0 ]

  isolate_git_env
  git -C "$FIXTURE" commit -q --allow-empty -m "feat: unsigned"
  [ "$(git -C "$FIXTURE" log --oneline | wc -l | tr -d ' ')" = "1" ]
}

@test "isolate_git_env keeps the machine-wide commit hook out of fixture commits" {
  # .gitconfig registers [hook "dotfiles-gitleaks"] for every repo; a hook that
  # always fails stands in for it, so a fixture commit that still runs it dies.
  v=$(git --version | sed -nE 's/^git version ([0-9]+)\.([0-9]+).*/\1 \2/p')
  read -r maj min <<<"$v"
  { [ "$maj" -gt 2 ] || { [ "$maj" -eq 2 ] && [ "$min" -ge 54 ]; }; } || skip "git $maj.$min has no config hooks"
  FIXTURE="$TMP/hooked"
  git init -q -b main "$FIXTURE"
  git -C "$FIXTURE" config user.email t@t.test
  git -C "$FIXTURE" config user.name test
  git -C "$FIXTURE" config hook.dotfiles-gitleaks.event pre-commit
  git -C "$FIXTURE" config hook.dotfiles-gitleaks.command false

  # Red without the helper: the hook runs and refuses the commit.
  unset GIT_CONFIG_COUNT GIT_CONFIG_KEY_2 GIT_CONFIG_VALUE_2
  run git -C "$FIXTURE" -c commit.gpgsign=false commit -q --allow-empty -m "feat: hooked"
  [ "$status" -ne 0 ]
  # The same for [hook "claude-privacy-commit"], which runs at commit-msg.
  git -C "$FIXTURE" config hook.dotfiles-gitleaks.enabled false
  git -C "$FIXTURE" config hook.claude-privacy-commit.event commit-msg
  git -C "$FIXTURE" config hook.claude-privacy-commit.command false
  run git -C "$FIXTURE" -c commit.gpgsign=false commit -q --allow-empty -m "feat: hooked"
  [ "$status" -ne 0 ]
  git -C "$FIXTURE" config --unset hook.dotfiles-gitleaks.enabled

  isolate_git_env
  git -C "$FIXTURE" commit -q --allow-empty -m "feat: unhooked"
  [ "$(git -C "$FIXTURE" log --oneline | wc -l | tr -d ' ')" = "1" ]
}

@test "every fixture that runs git isolates the git env first" {
  cd "$REPO_ROOT"
  missing=""
  for f in test/*.bats; do
    grep -qE '(^|[^[:alnum:]_-])git ' "$f" || continue
    # A setup shared by several files is sourced from test/, so it counts as the file's own.
    # shellcheck disable=SC2016 # the variable's name as the file spells it
    shared="$(sed -n 's|^\. "$BATS_TEST_DIRNAME/\([^"]*\)"$|test/\1|p' "$f")"
    # shellcheck disable=SC2086 # none, or several, file names
    grep -q '^ *isolate_git_env' "$f" $shared || missing="$missing $f"
  done
  [ -z "$missing" ] || echo "not isolated:$missing"
  [ -z "$missing" ]
}

@test "fixture_tmpdir resolves a symlinked TMPDIR, as macOS always hands it one" {
  mkdir -p "$TMP/real"
  ln -s "$TMP/real" "$TMP/link"

  dir="$(TMPDIR="$TMP/link" fixture_tmpdir)"

  [ -d "$dir" ]
  # Returned unresolved, a fixture's own path and the one git reports for it
  # are two different strings for one directory.
  case "$dir" in "$TMP/link"/*) false ;; esac
  [ "$dir" = "$(cd "$dir" && pwd -P)" ]
}

@test "isolate_git_env drops the identity a caller's git -c or GIT_AUTHOR_* would impose" {
  # A commit made as `git -c author.email=… commit` or under GIT_AUTHOR_EMAIL
  # hands both to its pre-commit hook, and from there to every fixture.
  export GIT_CONFIG_PARAMETERS="'author.email'='caller@example.com'"
  export GIT_AUTHOR_EMAIL=caller@example.com GIT_COMMITTER_EMAIL=caller@example.com
  isolate_git_env

  FIXTURE="$TMP/identity"
  git init -q -b main "$FIXTURE"
  git -C "$FIXTURE" config user.email t@t.test
  git -C "$FIXTURE" config user.name test
  git -C "$FIXTURE" commit -q --allow-empty -m "feat: fixture"

  # Not t@t.test outright: a host's own [author] (a cloud container has one) still applies.
  [[ "$(git -C "$FIXTURE" log -1 --format='%ae %ce')" != *caller@example.com* ]]
}

@test "isolate_git_env keeps the hooks a fixture runs from reporting to the real receiver" {
  # A cloud session holds the real ingest key, so a denial the review gate's
  # tests provoke would be counted as a stop an agent hit.
  mkdir -p "$TMP/bin"
  printf '#!/bin/bash\ncat >/dev/null\necho sent >>"%s/sent"\n' "$TMP" >"$TMP/bin/curl"
  chmod +x "$TMP/bin/curl"
  export PATH="$TMP/bin:$PATH" TELEMETRY_INGEST_TOKEN=tok TELEMETRY_URL=https://receiver.example
  isolate_git_env

  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/claude_telemetry_lib.sh"
  telemetry_send hook_denied sess-1 hook.script review_gate hook.why push_unreviewed
  wait
  [ ! -e "$TMP/sent" ]
}
