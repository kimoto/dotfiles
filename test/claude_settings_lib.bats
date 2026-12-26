#!/usr/bin/env bats

# Tests for bin/claude_settings_lib.sh through a minimal installer, for the merge
# contract every bin/install_claude_*.sh takes from it. Each runs on a throwaway $HOME.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  TMP="$(mktemp -d)"
  export HOME="$TMP/home"
  unset CLAUDE_HOOK_BIN
  SETTINGS="$HOME/.claude/settings.json"
  mkdir -p "$HOME/.claude"
  SCRIPT="$TMP/install_x.sh"
  cat >"$SCRIPT" <<EOS
#!/bin/sh
. "$REPO_ROOT/bin/claude_settings_lib.sh"
settings_open "\$@"
STRIP=\$(strip_def strip_x 'contains("x.sh")')
if [ "\$MODE" = install ]; then
  jq --arg c "\$(guarded x.sh)" "\$STRIP"'
    strip_x | .hooks.Stop += [{hooks: [{type: "command", command: \$c}]}]' "\$SETTINGS" >"\$tmp"
else
  jq "\$STRIP strip_x" "\$SETTINGS" >"\$tmp"
fi
settings_commit "x hooks"
EOS
  chmod +x "$SCRIPT"
}

teardown() {
  rm -rf "$TMP"
}

# x_hooks: how many hooks of the installer's own the settings hold.
x_hooks() {
  jq '[.hooks[]?[]?.hooks[]?.command | select(contains("x.sh"))] | length' "$SETTINGS"
}

@test "install adds its hook and keeps the settings and hooks it does not own" {
  echo '{"model":"m","hooks":{"Stop":[{"hooks":[{"type":"command","command":"mine"}]}]}}' >"$SETTINGS"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"x hooks registered in $SETTINGS"* ]]
  [ "$(x_hooks)" -eq 1 ]
  [ "$(jq -r .model "$SETTINGS")" = m ]
  [ "$(jq -r '.hooks.Stop[0].hooks[0].command' "$SETTINGS")" = mine ]
}

@test "a second install changes nothing and says nothing" {
  "$SCRIPT"
  cp "$SETTINGS" "$TMP/first"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  cmp "$TMP/first" "$SETTINGS"
}

@test "uninstall takes out its own hook alone" {
  echo '{"model":"m","hooks":{"Stop":[{"hooks":[{"type":"command","command":"mine"}]}]}}' >"$SETTINGS"
  "$SCRIPT"
  run "$SCRIPT" --uninstall
  [ "$status" -eq 0 ]
  [ "$(x_hooks)" -eq 0 ]
  [ "$(jq -c . "$SETTINGS")" = \
    '{"model":"m","hooks":{"Stop":[{"hooks":[{"type":"command","command":"mine"}]}]}}' ]
}

@test "uninstall with no settings file makes none" {
  run "$SCRIPT" --uninstall
  [ "$status" -eq 0 ]
  [ ! -e "$SETTINGS" ]
}

@test "settings that are not JSON are left as they are, with a warning" {
  echo '{"model":' >"$SETTINGS"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"invalid JSON; leaving it untouched"* ]]
  [ "$(cat "$SETTINGS")" = '{"model":' ]
}

@test "a hooks shape Claude Code does not document is left as it is, with a warning" {
  echo '{"hooks":{"Stop":"x"}}' >"$SETTINGS"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"unexpected .hooks shape"* ]]
  [ "$(cat "$SETTINGS")" = '{"hooks":{"Stop":"x"}}' ]
}

@test "a symlinked settings file stays a symlink" {
  echo '{}' >"$TMP/real.json"
  ln -s "$TMP/real.json" "$SETTINGS"
  # Git Bash's ln -s copies, so there is no link to keep there.
  [ -L "$SETTINGS" ] || skip "ln -s copies"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -L "$SETTINGS" ]
  [ "$(x_hooks)" -eq 1 ]
}

@test "a hook directory the command could not hold unescaped is refused" {
  local bad
  # shellcheck disable=SC2016 # the characters themselves
  for bad in 'a"b' 'a$b' 'a`b' 'a\b'; do
    CLAUDE_HOOK_BIN=$bad run "$SCRIPT"
    [ "$status" -eq 1 ] || { echo "accepted: $bad"; false; }
  done
  [ ! -e "$SETTINGS" ]
}

@test "a hook in a named checkout fails aloud when that checkout is out of reach" {
  CLAUDE_HOOK_BIN="$TMP/gone" "$SCRIPT"
  run sh -c "$(jq -r '.hooks.Stop[0].hooks[0].command' "$SETTINGS")"
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/gone/x.sh is out of reach"* ]]
}

@test "a hook in the default ~/bin is a quiet no-op while the script is missing" {
  "$SCRIPT"
  run sh -c "$(jq -r '.hooks.Stop[0].hooks[0].command' "$SETTINGS")"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# shared_group_settings: a group where our hook sits beside a foreign one, and
# an event that holds nothing but our hook.
shared_group_settings() {
  cat >"$SETTINGS" <<'JSON'
{"hooks":{
  "PreToolUse":[
    {"matcher":"Bash","hooks":[
      {"type":"command","command":"x.sh"},
      {"type":"command","command":"keep.sh","timeout":42}]},
    {"hooks":[{"type":"command","command":"x.sh"}]}],
  "SessionStart":[{"hooks":[{"type":"command","command":"x.sh"}]}]
}}
JSON
}

# shared_group_kept [ARG...]: runs the installer twice; the foreign hook keeps
# its matcher and timeout, emptied groups and events go, a rerun changes nothing.
shared_group_kept() {
  "$SCRIPT" "$@"
  [ "$(jq -c .hooks.PreToolUse "$SETTINGS")" = \
    '[{"matcher":"Bash","hooks":[{"type":"command","command":"keep.sh","timeout":42}]}]' ]
  jq -e '.hooks | has("SessionStart") | not' "$SETTINGS"
  cp "$SETTINGS" "$TMP/first"
  "$SCRIPT" "$@"
  cmp "$TMP/first" "$SETTINGS"
}

@test "install keeps a foreign hook that shares a group with ours" {
  shared_group_settings
  shared_group_kept
  [ "$(x_hooks)" -eq 1 ]
}

@test "uninstall keeps a foreign hook that shares a group with ours" {
  shared_group_settings
  shared_group_kept --uninstall
  [ "$(x_hooks)" -eq 0 ]
}
