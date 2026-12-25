#!/usr/bin/env bats

# Behavioural tests for bin/brew_bundle_install.sh, the interactive (human-only)
# `brew bundle install` runner.
#
# The interactive flow itself needs a real terminal, which bats does not have —
# and that is exactly the point: the script must refuse to do anything without
# one, so an AI agent, CI, or a shell hook can never trigger installs. These
# tests cover that guard plus the pure log-parsing helpers, which are unit
# tested by sourcing the script (the source guard skips the main flow).

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  SCRIPT="$REPO_ROOT/bin/brew_bundle_install.sh"
  TMP="$(mktemp -d)"

  # Fixture: representative failure output from a real `brew bundle install`.
  LOG="$TMP/bundle.log"
  cat >"$LOG" <<'EOF'
Fetching cleanshot, rectangle, stats
Using nikitabobko/tap
Error: Refusing to load cask nikitabobko/tap/aerospace from untrusted tap nikitabobko/tap.
Run `brew trust --cask nikitabobko/tap/aerospace` or `brew trust nikitabobko/tap` to trust it.
Upgrading rectangle
Warning: Reverting upgrade for Cask rectangle
Error: rectangle: It seems there is already an App at '/Applications/Rectangle.app'.
Installing aerospace has failed!
Upgrading rectangle has failed!
`brew bundle` failed! 2 Brewfile dependencies failed to install
EOF

  # Stub brew that records being called; the no-tty guard must fire before
  # brew is ever reached.
  STUB="$TMP/stubbin"
  mkdir -p "$STUB"
  cat >"$STUB/brew" <<STUBEOF
#!/bin/bash
touch "$TMP/brew_was_called"
exit 0
STUBEOF
  chmod +x "$STUB/brew"
  PATH="$STUB:$PATH"
}

teardown() {
  rm -rf "$TMP"
}

@test "refuses to run without a terminal and never calls brew" {
  run "$SCRIPT" </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"terminal"* ]]
  [ ! -e "$TMP/brew_was_called" ]
}

@test "on a terminal without brew it fails and says what to run first" {
  # Past the terminal guard, so it needs a real one.
  command -v python3 >/dev/null || skip "python3 not installed"
  bin="$TMP/nobrew"
  mkdir "$bin"
  for c in bash dirname readlink; do ln -s "$(command -v "$c")" "$bin/$c"; done
  # Not pty.spawn, which can wait forever once its own stdin is at its end.
  # The alarm ends a script that waits for an answer.
  run python3 -c 'import os, pty, signal, sys
pid, fd = pty.fork()
if pid == 0:
    os.execve(sys.argv[2], sys.argv[2:], dict(os.environ, PATH=sys.argv[1]))
signal.alarm(10)
try:
    while True:
        out = os.read(fd, 1024)
        if not out:
            break
        os.write(1, out)
except OSError:  # how Linux reports the terminal closing
    pass
sys.exit(os.WEXITSTATUS(os.waitpid(pid, 0)[1]))' "$bin" "$(command -v bash)" "$SCRIPT" </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"brew not found"* ]]
}

@test "--help prints usage without needing a terminal" {
  run "$SCRIPT" --help </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage:"* ]]
  [ ! -e "$TMP/brew_was_called" ]
}

@test "rejects unknown arguments" {
  run "$SCRIPT" --bogus </dev/null
  [ "$status" -eq 2 ]
  [ ! -e "$TMP/brew_was_called" ]
}

# The prompt defaults to yes: drift is normally something you want installed,
# so Enter proceeds. Only an explicit n — or no answer at all — declines.
@test "confirm: a bare Enter accepts" {
  run bash -c "source '$SCRIPT'; printf '\\n' | confirm 'go?'"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[Y/n]"* ]]
}

@test "confirm: an explicit n declines" {
  run bash -c "source '$SCRIPT'; printf 'n\\n' | confirm 'go?'"
  [ "$status" -ne 0 ]
}

@test "confirm: y accepts" {
  run bash -c "source '$SCRIPT'; printf 'y\\n' | confirm 'go?'"
  [ "$status" -eq 0 ]
}

@test "confirm: closed stdin declines rather than defaulting to yes" {
  run bash -c "source '$SCRIPT'; confirm 'go?' </dev/null"
  [ "$status" -ne 0 ]
}

@test "parse_untrusted_taps extracts the tap name once" {
  run bash -c "source '$SCRIPT'; parse_untrusted_taps '$LOG'"
  [ "$status" -eq 0 ]
  [ "$output" = "nikitabobko/tap" ]
}

@test "parse_app_conflicts extracts the conflicting cask name" {
  run bash -c "source '$SCRIPT'; parse_app_conflicts '$LOG'"
  [ "$status" -eq 0 ]
  [ "$output" = "rectangle" ]
}

@test "parse_failed_deps lists every failed dependency" {
  run bash -c "source '$SCRIPT'; parse_failed_deps '$LOG'"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "aerospace" ]
  [ "${lines[1]}" = "rectangle" ]
}

@test "failing_askpass resolves to an absolute executable path" {
  # sudo exec()s the askpass helper, so a bare builtin name like "false"
  # (what `command -v false` returns in bash) silently disables the guard
  # and sudo falls back to prompting on the tty mid-unattended-pass.
  run bash -c "source '$SCRIPT'; failing_askpass"
  [ "$status" -eq 0 ]
  [[ "$output" == /* ]]
  [ -x "$output" ]
}

@test "unattended pass sets SUDO_ASKPASS, the variable brew honours" {
  # Homebrew's env_config recognises plain SUDO_ASKPASS (not HOMEBREW_-prefixed)
  # and only passes sudo -A when that exact key is present.
  grep -q 'SUDO_ASKPASS=' "$SCRIPT"
  ! grep -q 'HOMEBREW_SUDO_ASKPASS' "$SCRIPT"
}

@test "parse helpers return nothing on a clean log" {
  local clean="$TMP/clean.log"
  echo "Using cleanshot" >"$clean"
  run bash -c "source '$SCRIPT'
    parse_untrusted_taps '$clean'; parse_app_conflicts '$clean'; parse_failed_deps '$clean'"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "count_entries counts taps, formulae and casks, not comments" {
  local bf="$TMP/Brewfile"
  printf '%s\n' '# a comment' 'tap "a/b"' 'brew "gh"' '  cask "stats"' '' >"$bf"
  run bash -c "source '$SCRIPT'; count_entries '$bf'"
  [ "$status" -eq 0 ]
  [ "$output" = "3" ]
}

@test "announce_batch names the batch right after the last entry line" {
  run bash -c "source '$SCRIPT'
    printf '%s\n' 'Using a/b' 'Upgrading gh' 'Using yq' '==> Fetching gh' | announce_batch 3"
  [ "$status" -eq 0 ]
  [ "${lines[2]}" = "Using yq" ]
  [ "${lines[3]}" = "==> Installing or upgrading 1 in one batch now: gh" ]
  [ "${lines[4]}" = "==> Fetching gh" ]
}

@test "announce_batch stays quiet when nothing needs installing" {
  run bash -c "source '$SCRIPT'
    printf '%s\n' 'Using gh' 'Using yq' | announce_batch 2"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' 'Using gh' 'Using yq')" ]
}

@test "announce_batch reads past brew's colour codes" {
  run bash -c "source '$SCRIPT'
    printf '\033[32mInstalling codex\033[0m\nUsing yq\n' | announce_batch 2"
  [ "$status" -eq 0 ]
  [ "${lines[2]}" = "==> Installing or upgrading 1 in one batch now: codex" ]
}

@test "each tap and cask gets its own answer from stdin" {
  cat >>"$LOG" <<'LOGEOF'
Error: Refusing to load cask x from untrusted tap alpha/tools.
Error: stats: It seems there is already an App at '/Applications/Stats.app'.
LOGEOF
  run bash -c 'source "$1"; resolve_conflicts "$2"; read -r end; [[ $end == done ]]' \
    _ "$SCRIPT" "$LOG" <<< $'n\nn\nn\nn\ndone'
  [ "$status" -eq 0 ]
  [ ! -e "$TMP/brew_was_called" ]
  [[ "$output" == *"Trust tap alpha/tools?"*"Trust tap nikitabobko/tap?"* ]]
  [[ "$output" == *"Force-upgrade cask rectangle?"*"Force-upgrade cask stats?"* ]]
}
