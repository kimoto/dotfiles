#!/usr/bin/env bats

# Exercise strip_def in bin/claude_settings_lib.sh through a real installer.
setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  SCRIPT="$BATS_TEST_DIRNAME/../bin/install_claude_review_gate.sh"
  SETTINGS="$HOME/.claude/settings.json"
  mkdir -p "$HOME/.claude"
  cat >"$SETTINGS" <<'JSON'
{
  "hooks": {
    "PreToolUse": [
      {"matcher": "Bash", "hooks": [
        {"type": "command", "command": "claude_review_gate.sh"},
        {"type": "command", "command": "keep.sh", "timeout": 42}
      ]},
      {"hooks": [{"type": "command", "command": "claude_review_gate.sh"}]}
    ],
    "Stop": [{"hooks": [{"type": "command", "command": "claude_review_gate.sh"}]}]
  }
}
JSON
}

check_merge() {
  "$SCRIPT" "$@"
  jq -e '
    (.hooks | has("Stop") | not) and
    .hooks.PreToolUse[0] == {
      matcher: "Bash", hooks: [{type: "command", command: "keep.sh", timeout: 42}]
    }
  ' "$SETTINGS"
  cp "$SETTINGS" "$HOME/first"
  "$SCRIPT" "$@"
  cmp "$HOME/first" "$SETTINGS"
}

@test "install preserves a shared group and registers the gate once" {
  check_merge
  jq -e '.hooks.PreToolUse | length == 2 and (.[1].hooks[0].command | contains("claude_review_gate.sh"))' "$SETTINGS"
}

@test "uninstall preserves a shared group and removes empty groups and events" {
  check_merge --uninstall
  jq -e '.hooks.PreToolUse | length == 1' "$SETTINGS"
}
