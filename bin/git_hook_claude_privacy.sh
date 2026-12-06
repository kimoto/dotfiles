#!/bin/bash
# Git hook for every repo on the machine, registered as config-based hooks in
# .gitconfig ([hook "claude-privacy-commit"] and [hook "claude-privacy-push"],
# Git 2.54+): when Claude Code commits to, or pushes to, a public GitHub repo,
# a second model reads what goes in and refuses it if it gives away the
# owner's private life (claude_privacy_lib.sh says what counts).
#
# ★Here and not in a Claude Code hook: git knows which repo it is in and
#  where a push goes. A hook that only sees the command text has to guess
#  that from cd, pushd, -C and the rest, and every guess left a gap.
# Only for Claude: CLAUDECODE=1 is set in its shells. A commit typed by hand
# is the owner's own call. --no-verify skips this; claude_public_privacy_check.sh
# covers that case from the command text.
#
# Usage (git runs it): git_hook_claude_privacy.sh commit-msg <message-file>
#                      git_hook_claude_privacy.sh pre-push <remote> <url>  (refs on stdin)
set -uo pipefail

[ "${CLAUDECODE:-}" = 1 ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0
here=$(dirname "$(readlink -f "$0" 2>/dev/null || echo "$0")")
# BSD readlink before macOS 12.3 has no -f; ~/bin's link is one hop.
[ -r "$here/claude_privacy_lib.sh" ] || here=$(dirname "$(readlink "$0" 2>/dev/null || echo "$0")")
# shellcheck source=bin/claude_privacy_lib.sh
. "$here/claude_privacy_lib.sh" || exit 0

# public_url <url>: true when it is a public GitHub repo.
public_url() {
  local t
  t=$(owner_repo "$1")
  [ -n "$t" ] || return 1
  # shellcheck disable=SC2086 # owner and repo, split on purpose
  is_public $t
}

# refused: count the block where the Claude Code hook counts its own, then fail.
refused() {
  "$here/claude_hook_report.sh" privacy_check private_text 2>/dev/null || true
  exit 1
}

case "${1:-}" in
  commit-msg)
    public_url "$(git remote get-url origin 2>/dev/null)" || exit 0
    text=$(
      grep -v '^#' "${2:?message file}" | section "commit message"
      # A merge's staged change is mostly what others wrote; what it resolved
      # itself is read at push, where git can tell the two apart.
      [ -e "$(git rev-parse --git-path MERGE_HEAD)" ] ||
        git diff --cached --no-color --no-ext-diff 2>/dev/null | grep '^[+@]' | section "change to commit"
    )
    privacy_verdict <<<"$text" || refused
    ;;
  pre-push)
    public_url "${3:-}" || exit 0
    commits=$(while read -r _ local_sha _ remote_sha; do
      [ -n "${local_sha//0/}" ] || continue # a branch being deleted publishes nothing
      # A remote tip this clone lacks (a force push over unfetched commits)
      # cannot bound the range; what no remote-tracking ref has seen can.
      if [ -n "${remote_sha//0/}" ] && git cat-file -e "$remote_sha^{commit}" 2>/dev/null; then
        range=("$remote_sha..$local_sha")
      else
        # Any remote: a fork's new branch starts from upstream commits others wrote.
        range=("$local_sha" --not --remotes)
      fi
      commits_text "${range[@]}"
    done)
    [ -n "$commits" ] || exit 0
    section "commits to push" <<<"$commits" | privacy_verdict || refused
    ;;
  *) exit 0 ;;
esac
