#!/usr/bin/env bats

# Tests for bin/tmux_forget_closed_state.sh, which .tmux.conf runs when the
# last shell exits so the next server start restores nothing. If it stops
# working, the closed windows quietly come back, and nobody can tell that
# from a restore they asked for.
#
# A stub tmux-resurrect helpers.sh stands in for the plugin, so the paths are
# the ones the test chose instead of options read from a tmux server.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  SCRIPT="$REPO_ROOT/bin/tmux_forget_closed_state.sh"
  TMP="$(mktemp -d "${TMPDIR:-/tmp}/forget_state.XXXXXXXX")"

  SAVES="$TMP/resurrect"
  export TMUX_PLUGIN_MANAGER_PATH="$TMP/plugins/"
  mkdir -p "$TMUX_PLUGIN_MANAGER_PATH/tmux-resurrect/scripts"
  cat >"$TMUX_PLUGIN_MANAGER_PATH/tmux-resurrect/scripts/helpers.sh" <<EOF
resurrect_dir() { echo "$SAVES"; }
resurrect_file_path() { echo "$SAVES/tmux_resurrect_new.txt"; }
last_resurrect_file() { echo "$SAVES/last"; }
EOF
}

teardown() {
  rm -rf "$TMP"
}

@test "points last at a new empty save and keeps the old one" {
  mkdir -p "$SAVES"
  echo "window	main	1" >"$SAVES/tmux_resurrect_old.txt"
  ln -s tmux_resurrect_old.txt "$SAVES/last"

  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(readlink "$SAVES/last")" = "tmux_resurrect_new.txt" ]
  [ -f "$SAVES/last" ]
  [ ! -s "$SAVES/last" ]
  [ -s "$SAVES/tmux_resurrect_old.txt" ]
}

@test "creates the save directory when resurrect has never saved" {
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$(readlink "$SAVES/last")" = "tmux_resurrect_new.txt" ]
  [ -f "$SAVES/last" ]
  [ ! -s "$SAVES/last" ]
}
