#!/usr/bin/env bats

# Behavioural tests for bin/brew_bundle_check.sh, the shell-startup reminder that
# nags when a Brewfile bundle has uninstalled packages.
#
# The script only prints the cached result of the *previous* check and refreshes
# the cache in a detached background job, so most tests assert in two steps: run
# once, wait_for the background refresh, then run again to observe the nag.
#
# Each test runs a *copy* of the script inside a throwaway repo with Brewfiles
# present and a stub `brew` on PATH whose exit code is scripted via
# BREW_CHECK_RC ("0" = satisfied, anything else = missing). XDG_CACHE_HOME is
# redirected into the temp dir so the 24h throttle stamp and the cached result
# file can be inspected and pre-seeded. Warnings go to stderr, which bats folds
# into $output.

setup() {
  # The opt-out a caller's shell may export would short-circuit every test
  # below into silence; the test that wants it sets it itself.
  unset DOTFILES_NO_BREW_CHECK
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  TMP="$(mktemp -d)"
  export XDG_CACHE_HOME="$TMP/cache"
  CACHE="$XDG_CACHE_HOME/dotfiles"

  REPO="$TMP/repo"
  mkdir -p "$REPO/bin"
  # Resolve symlinks (e.g. macOS's /var -> /private/var) so $REPO matches what
  # the script under test reports after its own `readlink -f`.
  REPO="$(cd "$REPO" && pwd -P)"
  cp "$REPO_ROOT/bin/brew_bundle_check.sh" "$REPO/bin/brew_bundle_check.sh"
  chmod +x "$REPO/bin/brew_bundle_check.sh"
  SCRIPT="$REPO/bin/brew_bundle_check.sh"
  # The script checks these by name; their contents are irrelevant to the stub.
  for f in Brewfile.standard Brewfile.extra Brewfile.macos Brewfile.linux; do
    echo "brew \"placeholder\"" >"$REPO/$f"
  done

  # Stub brew: `brew bundle check ...` exits with BREW_CHECK_RC (default 0).
  STUB="$TMP/stubbin"
  mkdir -p "$STUB"
  cat >"$STUB/brew" <<'STUBEOF'
#!/bin/bash
if [ "$1" = "bundle" ] && [ "$2" = "check" ]; then
  [ -n "${BREW_CHECK_OUT:-}" ] && printf '%s\n' "$BREW_CHECK_OUT"
  exit "${BREW_CHECK_RC:-0}"
fi
exit 0
STUBEOF
  chmod +x "$STUB/brew"
  PATH="$STUB:$PATH"
  # No auto-upgrade agent unless a test installs one.
  export HOME="$TMP/home"
  AUTO_PLIST="$HOME/Library/LaunchAgents/local.dotfiles.brew-auto-upgrade.plist"
  AUTO_STAMP="$CACHE/brew_auto_upgrade_ok"
}

# Pretend the agent is installed and last succeeded $1 seconds ago (omit $1
# for "never").
install_agent() {
  mkdir -p "${AUTO_PLIST%/*}" "$CACHE"
  : >"$AUTO_PLIST"
  if [ -n "${1:-}" ]; then
    echo "$(( $(date +%s) - $1 ))" >"$AUTO_STAMP"
  fi
}

FORMULA_DRIFT=$'Satisfy missing dependencies.\n→ Formula jq needs to be installed or updated.'
CASK_DRIFT=$'→ Formula jq needs to be installed or updated.\n→ Cask stats needs to be installed or updated.'
TAP_FORMULA_DRIFT='→ Formula owner/tap/thing needs to be installed or updated.'

teardown() {
  # The detached background refresh may still be creating the lock dir / cache
  # tmp files inside $TMP while rm -rf walks it, which makes rm fail with
  # "Directory not empty" (seen in CI). Retry until the writer has exited.
  for _ in $(seq 1 50); do
    rm -rf "$TMP" 2>/dev/null || true
    [ ! -e "$TMP" ] && return 0
    sleep 0.1
  done
  rm -rf "$TMP"
}

# Poll until the condition holds (~5s timeout) — the detached background
# refresh leaves no process handle to wait on.
wait_for() {
  for _ in $(seq 1 50); do
    eval "$1" && return 0
    sleep 0.1
  done
  echo "timed out waiting for: $1" >&2
  return 1
}

@test "DOTFILES_NO_BREW_CHECK short-circuits with no output" {
  BREW_CHECK_RC=1 DOTFILES_NO_BREW_CHECK=1 run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "stays silent when brew is not installed" {
  # Run with a PATH that has neither the stub nor a real brew.
  PATH="/nonexistent" run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "first run is silent and populates the cache in the background" {
  BREW_CHECK_RC=1 run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  wait_for '[ -s "$CACHE/brew_missing" ]'
  [ -f "$CACHE/last_brew_check" ]
}

@test "silent when all bundles are satisfied" {
  BREW_CHECK_RC=0 run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  # The result cache exists but is empty.
  wait_for '[ -f "$CACHE/brew_missing" ]'
  [ ! -s "$CACHE/brew_missing" ]
  # Warm cache: still silent.
  BREW_CHECK_RC=0 run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "warns from the cached result and names the unsatisfied bundle" {
  BREW_CHECK_RC=1 run "$SCRIPT"
  wait_for '[ -s "$CACHE/brew_missing" ]'
  BREW_CHECK_RC=1 run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[brew]"* ]]
  [[ "$output" == *"Brewfile.standard"* ]]
  # `brew bundle check` fails for outdated packages too, so the nag must not
  # claim they are merely uninstalled.
  [[ "$output" == *"missing or outdated"* ]]
  # A pull that changed a Brewfile may have changed mise.toml or a hook too,
  # so the fix offered is the whole bootstrap, once, not one Brewfile.
  # Split, so test/tmux_private_tmpdir.bats does not read it as a run.
  [[ "$output" == *"$REPO"/bin"/mkworld.sh"* ]]
  # Every failing Brewfile is named on that one line, not just the first.
  [[ "$output" == *"in Brewfile.standard, Brewfile.extra, Brewfile."* ]]
  [[ "$output" != *"brew bundle install"* ]]
  [ "$(printf '%s\n' "$output" | grep -c mkworld.sh)" -eq 1 ]
}

@test "a pending nag is re-checked every startup and clears once satisfied" {
  BREW_CHECK_RC=1 run "$SCRIPT" # seed a "missing" cache
  wait_for '[ -s "$CACHE/brew_missing" ]'

  # Bundles are satisfied now: this shell still shows the cached nag, but the
  # background re-check runs despite the fresh 24h stamp and clears it.
  BREW_CHECK_RC=0 run "$SCRIPT"
  [[ "$output" == *"Brewfile.standard"* ]]
  wait_for '[ ! -s "$CACHE/brew_missing" ]'
  BREW_CHECK_RC=0 run "$SCRIPT"
  [ -z "$output" ]
}

@test "trusts a satisfied cache for 24h without re-checking" {
  BREW_CHECK_RC=0 run "$SCRIPT"
  wait_for '[ -f "$CACHE/brew_missing" ]'
  [ ! -s "$CACHE/brew_missing" ]
  # Within 24h the stub flipping to "missing" must NOT repopulate the cache.
  BREW_CHECK_RC=1 run "$SCRIPT"
  [ -z "$output" ]
  # Give a rogue background re-check time to write the cache; it must not have.
  sleep 1
  [ ! -s "$CACHE/brew_missing" ]
}

@test "re-checks in the background once the stamp is older than 24h" {
  BREW_CHECK_RC=1 run "$SCRIPT" # seed a "missing" cache
  wait_for '[ -s "$CACHE/brew_missing" ]'

  # Backdate the stamp beyond 24h; a now-satisfied check clears the nag, but
  # only for the *next* shell — this session still shows the stale nag.
  echo "$(( $(date +%s) - 90000 ))" >"$CACHE/last_brew_check"
  BREW_CHECK_RC=0 run "$SCRIPT"
  [[ "$output" == *"Brewfile.standard"* ]]
  wait_for '[ ! -s "$CACHE/brew_missing" ]'
  BREW_CHECK_RC=0 run "$SCRIPT"
  [ -z "$output" ]
}

@test "startup does not block on a slow brew bundle check" {
  # Stub sleeps 3s per bundle check; the foreground script must return before
  # even a single check could have finished.
  cat >"$STUB/brew" <<'STUBEOF'
#!/bin/bash
if [ "$1" = "bundle" ] && [ "$2" = "check" ]; then
  sleep 3
  exit 1
fi
exit 0
STUBEOF
  chmod +x "$STUB/brew"

  start=$(date +%s)
  "$SCRIPT" >/dev/null 2>&1
  elapsed=$(( $(date +%s) - start ))
  [ "$elapsed" -lt 3 ]
}

@test "foreground spawns no helper processes when there is nothing to report" {
  # Same budget as dotfiles_sync_check.sh: with an empty cache the foreground
  # prints nothing, so it must also resolve nothing. Stub every helper the
  # script uses to sleep 3s — if the repo-root resolution, the platform
  # Brewfile pick or the cache mkdir is still on the foreground path, this
  # cannot return in under 3 seconds.
  STUB2="$TMP/stubbin2"
  mkdir -p "$STUB2"
  for c in readlink dirname mkdir uname; do
    printf '#!/bin/bash\nsleep 3\nexit 0\n' >"$STUB2/$c"
    chmod +x "$STUB2/$c"
  done

  start=$(date +%s)
  PATH="$STUB2:$PATH" "$SCRIPT" >/dev/null 2>&1
  elapsed=$(( $(date +%s) - start ))
  [ "$elapsed" -lt 3 ]
}

@test "formula-only drift is left to a working auto-upgrade agent" {
  install_agent 60
  BREW_CHECK_RC=1 BREW_CHECK_OUT="$FORMULA_DRIFT" run "$SCRIPT"
  wait_for '[ -f "$CACHE/brew_missing" ]'
  BREW_CHECK_RC=1 BREW_CHECK_OUT="$FORMULA_DRIFT" run "$SCRIPT"
  [ -z "$output" ]
}

@test "cask drift is still reported while the agent works" {
  install_agent 60
  BREW_CHECK_RC=1 BREW_CHECK_OUT="$CASK_DRIFT" run "$SCRIPT"
  wait_for '[ -s "$CACHE/brew_missing" ]'
  BREW_CHECK_RC=1 BREW_CHECK_OUT="$CASK_DRIFT" run "$SCRIPT"
  [[ "$output" == *"missing or outdated packages in Brewfile.standard"* ]]
  [[ "$output" == *"mkworld.sh"* ]]
  [[ "$output" != *"auto-upgrade"* ]]
}

@test "a third-party tap formula is still reported while the agent works" {
  install_agent 60
  BREW_CHECK_RC=1 BREW_CHECK_OUT="$TAP_FORMULA_DRIFT" run "$SCRIPT"
  wait_for '[ -s "$CACHE/brew_missing" ]'
  BREW_CHECK_RC=1 BREW_CHECK_OUT="$TAP_FORMULA_DRIFT" run "$SCRIPT"
  [[ "$output" == *"missing or outdated packages in Brewfile.standard"* ]]
}

@test "an agent that has not succeeded for days is reported, with its drift" {
  install_agent $(( 4 * 86400 ))
  BREW_CHECK_RC=1 BREW_CHECK_OUT="$FORMULA_DRIFT" run "$SCRIPT"
  wait_for '[ -s "$CACHE/brew_missing" ]'
  BREW_CHECK_RC=1 BREW_CHECK_OUT="$FORMULA_DRIFT" run "$SCRIPT"
  [[ "$output" == *"auto-upgrade has not succeeded since 20"* ]]
  [[ "$output" == *"missing or outdated packages in Brewfile.standard"* ]]
}

@test "an agent that never succeeded is reported even with nothing to install" {
  install_agent
  BREW_CHECK_RC=0 run "$SCRIPT"
  wait_for '[ -s "$CACHE/brew_missing" ]'
  BREW_CHECK_RC=0 run "$SCRIPT"
  [[ "$output" == *"auto-upgrade has not succeeded since never"* ]]
  [[ "$output" != *"mkworld.sh"* ]]
}

@test "without the agent, formula drift is reported as before" {
  BREW_CHECK_RC=1 BREW_CHECK_OUT="$FORMULA_DRIFT" run "$SCRIPT"
  wait_for '[ -s "$CACHE/brew_missing" ]'
  BREW_CHECK_RC=1 BREW_CHECK_OUT="$FORMULA_DRIFT" run "$SCRIPT"
  [[ "$output" == *"missing or outdated packages in Brewfile.standard"* ]]
  [[ "$output" != *"auto-upgrade"* ]]
}

# A satisfied cache, checked just now.
seed_satisfied_cache() {
  mkdir -p "$CACHE"
  : >"$CACHE/brew_missing"
  date +%s >"$CACHE/last_brew_check"
  # The Brewfiles were written before the check.
  touch -d '1 hour ago' "$REPO"/Brewfile.* 2>/dev/null || touch -t "$(date -v-1H +%Y%m%d%H%M)" "$REPO"/Brewfile.*
}

@test "--trusted accepts a fresh satisfied cache, even with the reminder turned off" {
  seed_satisfied_cache
  DOTFILES_NO_BREW_CHECK=1 run "$SCRIPT" --trusted
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "--trusted refuses a cache that names a bundle" {
  seed_satisfied_cache
  echo Brewfile.extra >"$CACHE/brew_missing"
  run "$SCRIPT" --trusted
  [ "$status" -eq 1 ]
}

@test "--trusted refuses a cache older than 24h" {
  seed_satisfied_cache
  echo "$(( $(date +%s) - 90000 ))" >"$CACHE/last_brew_check"
  run "$SCRIPT" --trusted
  [ "$status" -eq 1 ]
}

@test "--trusted refuses a cache older than a Brewfile" {
  seed_satisfied_cache
  echo "$(( $(date +%s) - 60 ))" >"$CACHE/last_brew_check"
  touch "$REPO/Brewfile.extra"
  run "$SCRIPT" --trusted
  [ "$status" -eq 1 ]
}

@test "--trusted refuses when there is no brew" {
  seed_satisfied_cache
  PATH="/nonexistent" run "$SCRIPT" --trusted
  [ "$status" -eq 1 ]
}

@test "--trusted refreshes nothing" {
  seed_satisfied_cache
  echo Brewfile.extra >"$CACHE/brew_missing"
  BREW_CHECK_RC=0 run "$SCRIPT" --trusted
  sleep 1
  [ "$(cat "$CACHE/brew_missing")" = Brewfile.extra ]
}
