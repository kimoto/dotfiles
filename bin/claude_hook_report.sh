#!/bin/bash
# Tells the owner's telemetry receiver that one of these Claude Code hooks
# stopped a call, and which one and why. Claude Code's own events name only
# the matcher (PreToolUse:Bash), so without this a week of denials cannot be
# told apart by script, and the wrong hook gets loosened.
#
# Usage: claude_hook_report.sh <script> <why> [session-id]
#   script, why: short words from the caller's fixed list (lowercase, _).
#   Anything else is refused, so a command or a message never reaches it.
#
# How it is sent, and where not: bin/claude_telemetry_lib.sh.
set -uo pipefail

script=${1:-} why=${2:-} session=${3:-}
word='^[a-z][a-z0-9_]{0,31}$'
[[ $script =~ $word && $why =~ $word ]] || exit 0

# shellcheck source=bin/claude_telemetry_lib.sh
. "${0%/*}/claude_telemetry_lib.sh"
telemetry_send hook_denied "$session" hook.script "$script" hook.why "$why"
exit 0
