#!/bin/sh
# Register (default) or remove (--uninstall) the after-push PR description
# reminder and the end-of-turn auto-merge check in ~/.claude/settings.json, so
# they fire in every repo, not only here.
# How the merge stays safe: bin/claude_settings_lib.sh. rmworld.sh runs --uninstall.
set -eu

# shellcheck source=bin/claude_settings_lib.sh
. "$(dirname "$(readlink -f "$0" || echo "$0")")/claude_settings_lib.sh"

GUARDED=$(guarded claude_pr_description_reminder.sh)
GUARDED_STOP=$(guarded claude_auto_merge_check.sh)

settings_open "$@"

STRIP=$(strip_def strip_pr 'contains("claude_pr_description_reminder.sh") or contains("claude_auto_merge_check.sh")')

if [ "$MODE" = "--uninstall" ]; then
  jq "$STRIP strip_pr" "$SETTINGS" >"$tmp"
else
  jq --arg cmd "$GUARDED" --arg stop "$GUARDED_STOP" "$STRIP"'
    strip_pr
    | .hooks.PostToolUse = ((.hooks.PostToolUse // [])
        + [{matcher: "Bash|PowerShell", hooks: [{type: "command", command: $cmd}]}])
    | .hooks.Stop = ((.hooks.Stop // [])
        + [{hooks: [{type: "command", command: $stop, timeout: 20}]}])
  ' "$SETTINGS" >"$tmp"
fi

settings_commit "PR hooks"
