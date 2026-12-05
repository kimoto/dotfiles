#!/usr/bin/env bats

# Behavioural tests for bin/bat_cache_refresh.sh. `bat` is a stub on PATH that
# reports temp config/cache dirs and records its `cache` calls, so no real bat
# or cache is touched.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  TMP="$(mktemp -d)"
  SCRIPT="$REPO_ROOT/bin/bat_cache_refresh.sh"
  export BAT_CONFIG="$TMP/config" BAT_CACHE="$TMP/cache" CALLS="$TMP/calls.log"
  mkdir -p "$BAT_CONFIG" "$BAT_CACHE"
  : >"$CALLS"
  STUB="$TMP/stubbin"
  mkdir -p "$STUB"
  cat >"$STUB/bat" <<'STUBEOF'
#!/bin/bash
case "$1" in
  --config-dir) echo "$BAT_CONFIG" ;;
  --cache-dir) echo "$BAT_CACHE" ;;
  cache) echo "bat $*" >>"$CALLS" ;;
esac
STUBEOF
  chmod +x "$STUB/bat"
  export PATH="$STUB:$PATH"
}

teardown() {
  rm -rf "$TMP"
}

@test "a cache with no custom theme or syntax is cleared, not rebuilt" {
  touch "$BAT_CACHE/metadata.yaml" "$BAT_CACHE/themes.bin"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "bat cache --clear" ]
}

@test "custom themes get the cache rebuilt" {
  mkdir -p "$BAT_CONFIG/themes"
  touch "$BAT_CONFIG/themes/mine.tmTheme" "$BAT_CACHE/metadata.yaml"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "bat cache --build" ]
}

@test "custom syntaxes get the cache rebuilt" {
  mkdir -p "$BAT_CONFIG/syntaxes"
  touch "$BAT_CONFIG/syntaxes/mine.sublime-syntax"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "bat cache --build" ]
}

@test "an empty themes dir and no cache leave bat alone" {
  mkdir -p "$BAT_CONFIG/themes"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -s "$CALLS" ]
}

@test "no bat on PATH is a skip, not a failure" {
  PATH="$TMP/empty" run /bin/bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"bat not found"* ]]
}
