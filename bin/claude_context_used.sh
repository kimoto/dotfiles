#!/bin/sh
# Prints how many tokens the last main-chain turn of a Claude Code transcript
# read (uncached + cache write + cache read): the size every next call pays for
# again. Hooks that act on the context size share this one reading.
#
# Usage: claude_context_used.sh <transcript.jsonl>
# Prints nothing when the size cannot be read; always exits 0.
# ⚠️ Reads only the transcript's tail: the hooks calling it run on every prompt
#    or tool call.
set -u

transcript=${1:-}
[ -r "$transcript" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0

# fromjson? skips a line that does not parse (a write in flight) instead of
# ending the stream there.
used=$(tail -n 100 "$transcript" 2>/dev/null | jq -Rr '
  fromjson? | select(.type == "assistant" and (.isSidechain | not))
  | .message.usage // empty
  | (.input_tokens // 0) + (.cache_creation_input_tokens // 0)
    + (.cache_read_input_tokens // 0)' 2>/dev/null | tail -n 1)
case "$used" in ''|*[!0-9]*) exit 0 ;; esac
printf '%s\n' "$used"
