#!/bin/bash
# Claude Code SessionStart hook: says so when gitleaks is missing or cannot
# scan here. claude_commit_secret_scan.sh refuses every commit while gitleaks
# is broken and lets every commit through without it; neither shows before
# the work is done.
#
# Tried on a made-up token, in the session's directory and with its repo's
# config, because a shim that refuses the directory or a broken .gitleaks.toml
# fails only there.
# ⚠️ Never stops a session: every path exits 0.
set -uo pipefail

command -v jq >/dev/null 2>&1 || exit 0
cwd=$(jq -r '.cwd // empty' 2>/dev/null) || exit 0
[ -z "$cwd" ] || cd "$cwd" 2>/dev/null || exit 0

say() {
  jq -nc --arg m "$1" '{systemMessage: $m,
    hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: $m}}'
  exit 0
}

command -v gitleaks >/dev/null 2>&1 ||
  say "gitleaks is not installed: commits here are not scanned for secrets. Install it before work that commits."

# A code of its own for a finding: gitleaks exits 1 for its own errors.
FOUND=3
args=(stdin --no-banner --redact --log-level error --exit-code "$FOUND")
root=$(git rev-parse --show-toplevel 2>/dev/null)
config=${root:+$root/.gitleaks.toml}
[ ! -r "$config" ] || args+=(--config "$config")
# Split so no scanner flags this file. A here-string, not a pipe: under
# pipefail a gitleaks that never reads its input would count as crashed.
head=a1B2c3D4e5F6g7H8i9 tail=J0k1L2m3N4o5P6q7R8
out=$(gitleaks "${args[@]}" 2>&1 <<<"ghp_$head$tail")
status=$?
[ "$status" -ne "$FOUND" ] || exit 0
# A repo's own config may drop the rule for this token, so there a miss is no fault.
[ "$status" -eq 0 ] && [ -r "$config" ] && exit 0
[ "$status" -ne 0 ] || out="it missed a made-up token"
say "gitleaks does not work here, so commits will be refused or go unscanned. Fix it before starting work: $(
  printf '%s' "$out" | head -n 3 | cut -c1-300)"
