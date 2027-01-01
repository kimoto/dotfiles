#!/bin/bash

# Hold a PR that changes what agents may do until it is marked `review: required`
# and carries the owner's box (docs/routine-prs.md#review-levels). The review
# level is the opener's judgement; this makes the call for the paths where a
# wrong `optional` would let an agent widen its own powers unread.
#
# Usage: check_review_level.sh BODY_FILE [BODY_EDITED_AT] < changed-paths
# BODY_EDITED_AT is when the PR body was last edited, empty or `null` for never. A box ticked in a
# body nobody has edited since the PR opened was ticked by the opener, not by the owner.
# Exit 0: nothing sensitive changed, or the body already asks for the owner.
# Exit 1: prints the sensitive paths; the caller holds the merge.

set -euo pipefail

body_file=${1:?usage: check_review_level.sh BODY_FILE [BODY_EDITED_AT] < changed-paths}
body_edited_at=${2-not-asked}

# Each entry is a path whose change can grant an agent more than it had.
# Anchored at the repo root, so a same-named file elsewhere does not match.
sensitive='^('
sensitive+='\.github/workflows/'          # CI: what runs with the repo token, and this check itself
sensitive+='|bin/check_review_level\.sh$' # this list; an edit binds only later PRs, but it still loosens
sensitive+='|bin/rule_change_ask\.sh$'   # what puts a change to the shared AI rules in front of the owner
sensitive+='|\.claude/settings\.json$'    # this repo's agent allow-list and hook registration
sensitive+='|\.claude/hooks/'             # the hooks that settings file registers
sensitive+='|claudecode/settings[^/]*\.json$' # user-wide agent permissions
sensitive+='|claudecode/agents/'          # subagents' tool lists
sensitive+='|codex/config\.toml$'         # Codex sandbox and approval policy
sensitive+='|bin/(install_)?claude_[^/]*\.sh$' # agent hooks and their installers
sensitive+='|bin/git_hook_(gitleaks|claude_privacy)\.sh$' # the verdicts the secret-scan and privacy hooks defer to
sensitive+='|bin/(refresh|setup)_cloud_session\.sh$' # what every cloud session runs as it starts
sensitive+='|bin/link_claude_dir\.sh$'   # what lands in ~/.claude there
sensitive+='|bin/web_reader\.sh$'        # the tools and hosts the reader of unknown pages gets
sensitive+='|claudecode/skills/web-reader/prompt\.md$' # and what that reader is told
sensitive+='|lefthook\.yml$'              # which local checks run before commit and push
sensitive+='|\.gitconfig\.agent$'         # the identity agent commits carry
sensitive+=')'

hits=$(grep -E "$sensitive" || true)
[ -z "$hits" ] && exit 0

# Both halves: the level, on the first `What changes for you:` line where
# docs/routine-prs.md puts it, and the box that makes require-checklist wait for the owner.
if grep -qE '\[review: required\]\(' < <(grep -m1 '^What changes for you: ' "$body_file") \
    && grep -qE '^[[:space:]]*[-*] \[[ xX]\] Owner read the diff' "$body_file"; then
    case "$body_edited_at" in
        '' | null) grep -qE '^[[:space:]]*[-*] \[[xX]\] Owner read the diff' "$body_file" || exit 0 ;;
        *) exit 0 ;;
    esac
    echo "The owner box was ticked when the PR opened. Untick it; the owner ticks it after reading the diff."
    exit 1
fi

echo "These paths change what agents may do, so the PR needs review: required and the owner box:"
printf '%s\n' "$hits" | sed 's/^/    /'
exit 1
