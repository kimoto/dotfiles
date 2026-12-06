#!/bin/sh
# Register (default) or remove (--uninstall) the gitleaks scan before a commit
# the model runs (claude_commit_secret_scan.sh), and the one-time privacy stop
# before it publishes to GitHub (claude_public_privacy_check.sh), in
# ~/.claude/settings.json.
# How the merge stays safe: bin/claude_settings_lib.sh. rmworld.sh runs --uninstall.
set -eu

# shellcheck source=bin/claude_settings_lib.sh
. "$(dirname "$(readlink -f "$0" || echo "$0")")/claude_settings_lib.sh"

COMMIT_SCAN=$(guarded claude_commit_secret_scan.sh)
PRIVACY_CHECK=$(guarded claude_public_privacy_check.sh)

settings_open "$@"

STRIP=$(strip_def strip_security \
  'contains("claude_commit_secret_scan.sh") or contains("claude_public_privacy_check.sh")')

if [ "$MODE" = "--uninstall" ]; then
  jq "$STRIP strip_security" "$SETTINGS" >"$tmp"
else
  jq --arg commit "$COMMIT_SCAN" --arg privacy "$PRIVACY_CHECK" "$STRIP"'
    def ensure($event; $matcher; $c; $timeout):
      .hooks[$event] = ((.hooks[$event] // [])
        + [{matcher: $matcher, hooks: [{type: "command", command: $c, timeout: $timeout}]}]);
    strip_security
    # gitleaks reads the whole diff; 30s covers a large one without letting a
    # hung scan hold the session.
    | ensure("PreToolUse"; "Bash|PowerShell"; $commit; 30)
    # A GitHub MCP write publishes as a push or gh does. 10s: it reads no
    # network and writes one file.
    | ensure("PreToolUse"; "Bash|PowerShell|mcp__.*github.*"; $privacy; 10)
  ' "$SETTINGS" >"$tmp"
fi

settings_commit "secret scan hook"
