#!/usr/bin/env bats

# A real run on a machine whose Brewfiles are already installed and current
# must not run `brew bundle install`: that only prints "Using" per line, and is
# most of what makes a run with nothing to do slow. brew is a stub here, so the
# test runs only where no real Homebrew sits at the prefixes mkworld.sh loads.

# The real PATH minus brew and every tool whose step would reach past the
# throwaway home: apt (OS packages), mise and lefthook (they write into this
# checkout), tmux, jq (the Claude hooks).
setup_file() {
  export BIN="$BATS_FILE_TMPDIR/bin"
  mkdir "$BIN"
  local dir f b
  local IFS=:
  for dir in $PATH; do
    for f in "$dir"/*; do
      [ -e "$f" ] || continue
      b="${f##*/}"
      case "$b" in brew|apt-get|dpkg-query|mise|lefthook|tmux|jq) continue ;; esac
      [ -e "$BIN/$b" ] || ln -s "$f" "$BIN/$b"
    done
  done
}

setup() {
  for prefix in /opt/homebrew /home/linuxbrew/.linuxbrew; do
    [ ! -x "$prefix/bin/brew" ] || skip "a real Homebrew at $prefix would answer instead of the stub"
  done
  [ -e "$BIN/zsh" ] || skip "zsh not installed"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/git_fixture_helpers.sh"
  isolate_git_env
  TMP="$(mktemp -d)"
  export HOME="$TMP/home"
  mkdir "$HOME"
  STUB="$TMP/stub"
  mkdir "$STUB"
  export BREW_LOG="$TMP/brew.log"
  # `brew bundle check` without --no-upgrade answers $CURRENT, and a call whose
  # words match $BREW_FAILS fails; everything else succeeds. Each call is logged.
  cat >"$STUB/brew" <<'SH'
#!/bin/sh
echo "$*" >>"$BREW_LOG"
case "$*" in
  ${BREW_FAILS:-none}) exit 1 ;;
  "bundle check --file="*) exit "$CURRENT" ;;
esac
exit 0
SH
  chmod +x "$STUB/brew"
}

teardown() {
  rm -rf "$TMP"
}

run_mkworld() {
  run env -u CI PATH="$STUB:$BIN" CURRENT="$1" "$REPO_ROOT/bin/mkworld.sh"
}

@test "installs nothing when every Brewfile is installed and current" {
  run_mkworld 0
  [ "$status" -eq 0 ]
  [[ "${lines[${#lines[@]}-1]}" == "mkworld: reached platform" ]]
  ! grep -q 'bundle install' "$BREW_LOG"
  ! grep -q -- '--no-upgrade' "$BREW_LOG"
}

@test "installs every Brewfile that is missing something or outdated" {
  run_mkworld 1
  [ "$status" -eq 0 ]
  [[ "${lines[${#lines[@]}-1]}" == "mkworld: reached platform" ]]
  grep -q 'bundle install --file=Brewfile.standard' "$BREW_LOG"
  grep -q "bundle install --file=$REPO_ROOT/Brewfile.extra" "$BREW_LOG"
}

@test "calls no brew bundle at all when the shell startup check already found every Brewfile satisfied" {
  mkdir -p "$HOME/.cache/dotfiles"
  : >"$HOME/.cache/dotfiles/brew_missing"
  date +%s >"$HOME/.cache/dotfiles/last_brew_check"
  run_mkworld 1
  [ "$status" -eq 0 ]
  [[ "${lines[${#lines[@]}-1]}" == "mkworld: reached platform" ]]
  ! grep -q '^bundle' "$BREW_LOG"
}

@test "--upgrade installs every Brewfile even when all are current and the cache trusts them" {
  mkdir -p "$HOME/.cache/dotfiles"
  : >"$HOME/.cache/dotfiles/brew_missing"
  date +%s >"$HOME/.cache/dotfiles/last_brew_check"
  run env -u CI PATH="$STUB:$BIN" CURRENT=0 "$REPO_ROOT/bin/mkworld.sh" --upgrade
  [ "$status" -eq 0 ]
  [[ "${lines[${#lines[@]}-1]}" == "mkworld: reached platform" ]]
  grep -q 'bundle install --file=Brewfile.standard' "$BREW_LOG"
  grep -q "bundle install --file=$REPO_ROOT/Brewfile.extra" "$BREW_LOG"
  grep -q "bundle install --file=$REPO_ROOT/Brewfile.linux" "$BREW_LOG"
}

@test "an unknown argument is a usage error before anything runs" {
  run env -u CI PATH="$STUB:$BIN" CURRENT=0 "$REPO_ROOT/bin/mkworld.sh" --no-such-flag
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage: mkworld.sh [--upgrade]"* ]]
  [ ! -e "$HOME/.bashrc" ]
}

@test "a Brewfile.extra that fails to install ends the climb at standard" {
  BREW_FAILS='bundle install *Brewfile.extra' run_mkworld 1
  [[ "${lines[${#lines[@]}-1]}" == "mkworld: reached standard (stopped: Brewfile.extra failed to install)" ]] ||
    return 1
  ! grep -q 'Brewfile.linux' "$BREW_LOG"
}

@test "a Brewfile.extra still missing something after its install ends the climb at standard" {
  BREW_FAILS='bundle check --no-upgrade *Brewfile.extra' run_mkworld 1
  [[ "${lines[${#lines[@]}-1]}" == "mkworld: reached standard (stopped: Brewfile.extra not satisfied)" ]]
}
