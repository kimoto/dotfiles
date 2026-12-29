#!/bin/bash
# Stops a `git commit` that Claude is about to run when gitleaks finds a secret
# in it. Claude Code PreToolUse hook for Bash and PowerShell, registered by
# bin/install_claude_secret_scan_hook.sh (and claudecode/settings-cloud.json).
#
# Only needed where Git is older than 2.54. On 2.54+ the .gitconfig hook
# (bin/git_hook_gitleaks.sh) scans every commit, Claude's or not.
#
# 1. Not a `git commit`: let it through.
# 2. Git will scan it itself: let it through. That is Git 2.54+ with the
#    .gitconfig hook, or a repo whose installed pre-commit runs gitleaks
#    (git_hook_gitleaks.sh --repo-owns, so the two cannot disagree).
#    --no-verify / -n skips those hooks, so such a commit is scanned here.
# 3. Otherwise scan the diff against HEAD plus untracked files, and block with
#    the redacted findings. Not only the index: Claude usually runs
#    `git add x && git commit` as one command, and x is not staged yet.
#    The repo's .gitleaks.toml / .gitleaksignore decide what counts.
#
# ⚠️ Fails open when it cannot tell (no gitleaks, not a repo, unparsable input):
#    a guard that blocks every commit on a machine without gitleaks is one that
#    gets removed.
set -uo pipefail

# $0 when readlink -f fails: Git Bash on a \\wsl.localhost path exits 1.
HERE=$(dirname "$(readlink -f "$0" || echo "$0")")

# Untracked files larger than this are skipped: a secret is rarely in one, and
# reading a build artefact would make every commit slow.
MAX_UNTRACKED_BYTES=1048576

command -v jq >/dev/null 2>&1 || exit 0
command -v gitleaks >/dev/null 2>&1 || exit 0

payload=$(cat 2>/dev/null) || exit 0
# Runs before every Bash call, so leave without starting jq when the command
# cannot be a commit.
# shellcheck source=bin/claude_shell_cmd.sh
. "$HERE/claude_shell_cmd.sh" || exit 1
shopt -s nocasematch
shell_cmd_squeeze "$payload"
[[ "$REPLY" == *commit* ]] || exit 0
shopt -u nocasematch
if shell_cmd_json "$payload" .tool_input.command cr:.cwd cr:.tool_name; then
  cmd=${SHELL_CMD_JSON[0]} cwd=${SHELL_CMD_JSON[1]} tool=${SHELL_CMD_JSON[2]}
else
  shell_cmd_json_one "$payload" .tool_input.command
  cmd=$REPLY
  shell_cmd_json_one "$payload" cr:.cwd
  cwd=$REPLY
  shell_cmd_json_one "$payload" cr:.tool_name
  tool=$REPLY
fi
[ -n "$cmd" ] || exit 0
shell_cmd_read_to "$tool" "$cmd"
cmd=$REPLY

# Same shape as bin/claude_pr_description_reminder.sh: git (with options such
# as -C <dir>) followed by commit, at the start of a command in the line.
commit_re="(^|[;&|(]|&&|\\|\\|)[[:space:]]*git${SHELL_CMD_GIT_OPTS}[[:space:]]+commit([[:space:]]|\$)"
shell_cmd_grep_q "$commit_re" "$cmd" || exit 0

# A cd or git -C before the commit moves it out of cwd.
git_sub_dir_to "$cmd" "${cwd:-.}" commit
dir=$REPLY
root=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) || exit 0

if ! git_skips_hooks "$cmd" commit; then
  # Git 2.54+ with the .gitconfig hook: git itself scans at commit time, or the
  # repo opted out of it (hook.dotfiles-gitleaks.enabled=false). Either way it
  # is not this hook's call.
  git_config_hook_runs "$root" git_hook_gitleaks.sh pre-commit && exit 0
  "$HERE/git_hook_gitleaks.sh" --repo-owns "$root" && exit 0
fi

args=(stdin --no-banner --no-color --redact --log-level error --exit-code 1)
[ -r "$root/.gitleaks.toml" ] && args+=(--config "$root/.gitleaks.toml")
args+=(--gitleaks-ignore-path "$root")

if git -C "$root" rev-parse --verify -q HEAD >/dev/null; then
  base=HEAD
else
  base=$(git -C "$root" hash-object -t tree /dev/null)
fi

report=$(
  {
    git -C "$root" diff --no-ext-diff --no-color "$base" 2>/dev/null
    # One find and one awk for all files, not a process per file: a repo with
    # thousands of untracked files would otherwise take seconds.
    # shellcheck disable=SC2016 # "$@" and "$0" belong to the inner sh
    (cd "$root" && git ls-files -z --others --exclude-standard 2>/dev/null |
      xargs -0 -r sh -c 'find "$@" -maxdepth 0 -type f -size -"$0"c -print0' "$((MAX_UNTRACKED_BYTES + 1))" |
      xargs -0 -r awk 'FNR == 1 { print "+++ " FILENAME } { print }')
  } | gitleaks "${args[@]}" -v 2>&1
  # gitleaks' own answer: under pipefail, one untracked file nobody can read
  # would otherwise refuse a clean commit.
  exit "${PIPESTATUS[1]}"
)
status=$?
[ "$status" -ne 0 ] || exit 0

# gitleaks exits 1 for its own errors too (a mise shim refusing an untrusted
# config, say), and other codes for a bad flag or a kill.
# Still refuse — nothing was scanned — but say what happened.
if ! printf '%s\n' "$report" | grep -q '^RuleID:'; then
  {
    echo "gitleaks could not scan this commit:"
    printf '%s\n' "$report" | head -n 5
    echo "Fix gitleaks and commit again; do not bypass this check yourself."
  } >&2
  exit 2
fi

{
  echo "gitleaks found what looks like a secret in the changes this commit can include (values redacted):"
  printf '%s\n' "$report" | grep -E '^(Finding|RuleID|File|Line|Secret):' | head -n 40
  echo "Remove it from the change (and rotate it if it is real) before committing."
  echo "If it is a false positive, first try to rename or reshape the data so the rule no longer matches"
  echo "(a field name, an id format); only if that cannot work, ask the user. Do not bypass this check yourself."
} >&2
exit 2
