#!/bin/sh
# Register (default) or remove (--uninstall) the "context is filling up" hook,
# the /clear handoff hooks, and the idle compaction minimum in
# ~/.claude/settings.json.
# How the merge stays safe: bin/claude_settings_lib.sh. rmworld.sh runs --uninstall.
set -eu

# shellcheck source=bin/claude_settings_lib.sh
. "$(dirname "$(readlink -f "$0" || echo "$0")")/claude_settings_lib.sh"

GUARDED=$(guarded claude_context_check.sh)
HANDOFF=$(guarded claude_handoff.sh)

# ★Idle compaction summarizes a conversation left ~54 minutes, before its 1h
# prompt cache expires; past that, the next prompt pays to cache it all again.
# Its stock 200K minimum would summarize work the handoff notice has not yet
# flagged, so it starts at that notice's first threshold (WARN_TOKENS in
# claude_context_check.sh; a test keeps the two equal).
IDLE_MIN=300000
# Minimums earlier installs wrote: still ours, so install moves them to
# IDLE_MIN and --uninstall removes them, instead of keeping them as hand-set.
IDLE_MIN_EARLIER="400000 250000 200000"

settings_open "$@"

# jq variables, not shell ones.
# shellcheck disable=SC2016
STRIP="$(strip_def strip_context 'contains("claude_context_check.sh") or contains("claude_handoff.sh")')"'
  # Only a value install writes or wrote: a hand-set minimum is not ours.
  def idle_min_is_ours:
    .env.CLAUDE_CODE_IDLE_COMPACT_MIN_TOKENS as $v
    | $v == $idle_min or ($idle_earlier | split(" ") | index($v) != null);
  def strip_idle_compaction:
    if idle_min_is_ours
    then del(.env.CLAUDE_CODE_IDLE_COMPACT_MIN_TOKENS)
      | if .env == {} then del(.env) else . end
    else . end;
'

if [ "$MODE" = "--uninstall" ]; then
  jq --arg idle_min "$IDLE_MIN" --arg idle_earlier "$IDLE_MIN_EARLIER" \
    "$STRIP strip_context | strip_idle_compaction" "$SETTINGS" >"$tmp"
else
  jq --arg cmd "$GUARDED" --arg handoff "$HANDOFF" --arg idle_min "$IDLE_MIN" \
    --arg idle_earlier "$IDLE_MIN_EARLIER" "$STRIP"'
    def ensure($event; $c):
      .hooks[$event] = ((.hooks[$event] // [])
        + [{hooks: [{type: "command", command: $c}]}]);
    strip_context
    # An earlier install wrote false; idle compaction stays on now.
    | if .idleCompaction == false then del(.idleCompaction) else . end
    | if .env.CLAUDE_CODE_IDLE_COMPACT_MIN_TOKENS and (idle_min_is_ours | not) then .
      else .env.CLAUDE_CODE_IDLE_COMPACT_MIN_TOKENS = $idle_min end
    # UserPromptSubmit, not Stop: its output reaches both the person
    # (systemMessage) and the model (additionalContext) before the turn starts.
    | ensure("UserPromptSubmit"; $cmd)
    # /clear fires SessionEnd (reason "clear") on the old session, then
    # SessionStart (source "clear") on the new one, both with the same cwd.
    | ensure("SessionEnd";   $handoff + " end")
    | ensure("SessionStart"; $handoff + " start")
  ' "$SETTINGS" >"$tmp"
fi

settings_commit "context and handoff hooks"
