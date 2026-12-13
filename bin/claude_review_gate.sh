#!/bin/bash
# Claude Code hook that reminds the agent, mechanically, to have its work
# looked at from other angles before it leaves the machine (registered by
# bin/install_claude_review_gate.sh, and by settings-cloud.json in a
# container). It is optional help for the agent's own judgement; a check that
# must hold belongs in CI.
#
#   PreToolUse (git push): a push is denied when the commits since the
#     branch's last review point change more lines than a budget — on a
#     feature branch and on a direct push to main alike. The review point is
#     the later of the last mark and the last stop the agent pushed through,
#     so a CI fix after either goes out, and a run of small pushes adds up;
#     what to review and how widely is the agent's call, guided by the skill.
#   PreToolUse (gh pr create, or a GitHub MCP create_pull_request): the first
#     create on a branch is denied once so the PR's title and body, which no
#     push carries, are checked against the rules. A later create whose HEAD
#     builds on the one asked about goes through; a branch reset or rebased
#     away, or a name reused once the work reached the default branch, is
#     asked again.
#   mark <repo-dir> <session-id>: record that the branch's HEAD is reviewed.
#
# Lines are a stand-in for how much a reviewer would have to read, not for
# risk: a one-line permission change fits the budget. The agent can still mark
# without reviewing; what the gate rules out is skipping review by not
# remembering it.
set -uo pipefail

state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/claude-review"
# Siblings of state_dir, so no branch name can collide with them: the HEAD a
# push was last stopped for, and the branches whose PR text was asked for.
pushed_dir="$state_dir-pushed"
pr_dir="$state_dir-pr"

branch_key() { printf '%s' "$1" | tr '/' '%'; }
# One file per repo and branch: two repos each have a main. cksum is POSIX, so
# a bare container has it where shasum may be missing.
repo_key() { printf '%s@%s' "$(branch_key "$2")" "$(printf '%s' "$1" | cksum | cut -d' ' -f1)"; }
mark_file() { printf '%s/%s' "$state_dir" "$(repo_key "$1" "$2")"; }

# The path this hook ran from, quoted for the agent to paste: a container has
# the repo's bin/, not ~/bin. Only built where an instruction needs it, since
# every Bash call runs this script.
gate_cmd() { printf '%q' "$(cd "$(dirname "$0")" && pwd -P)/$(basename "$0")"; }

# default_ref <dir>: the remote's default branch, or nothing when the clone
# does not know it.
default_ref() {
  git -C "$1" symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null ||
    git -C "$1" rev-parse -q --symbolic-full-name --verify refs/remotes/origin/main 2>/dev/null
}

# builds_on <dir> <old> <new>: new is old with commits on top, or old amended.
# An amend keeps the parent and the author date; a reset and a fresh commit
# share only the parent, so the date tells them apart. Never true once old is
# on the remote's default branch: that line is finished.
builds_on() {
  [ -n "$2" ] && [ -n "$3" ] || return 1
  local def a b
  def=$(default_ref "$1")
  [ -n "$def" ] && git -C "$1" merge-base --is-ancestor "$2" "$def" 2>/dev/null && return 1
  git -C "$1" merge-base --is-ancestor "$2" "$3" 2>/dev/null && return 0
  a=$(git -C "$1" log -1 --format='%P %ad' --date=raw "$2" 2>/dev/null) || return 1
  b=$(git -C "$1" log -1 --format='%P %ad' --date=raw "$3" 2>/dev/null) || return 1
  [ -n "$a" ] && [ "$a" = "$b" ]
}

if [ "${1:-}" = mark ]; then
  dir=${2:?usage: claude_review_gate.sh mark <repo-dir> <session-id>}
  session=${3:-}
  branch=$(git -C "$dir" symbolic-ref --short -q HEAD) || { echo "not on a branch: $dir" >&2; exit 1; }
  sha=$(git -C "$dir" rev-parse HEAD) || exit 1
  dir=$(git -C "$dir" rev-parse --show-toplevel) || exit 1
  mkdir -p "$state_dir"
  # Marks of branches that are gone, and stops nobody will hit again, would
  # otherwise pile up forever.
  for f in "$state_dir"/*; do
    [ -f "$f" ] || continue
    read -r _ _ fdir <"$f"
    name=$(basename "$f")
    git -C "$fdir" rev-parse -q --verify "refs/heads/$(printf '%s' "${name%@*}" | tr '%' '/')" >/dev/null 2>&1 \
      || rm -f "$f"
  done
  find "$pushed_dir" "$pr_dir" -type f -mtime +30 -delete 2>/dev/null
  # "-" holds the field when there is no session: read collapses an empty one,
  # and the dir would land in the wrong field.
  printf '%s %s %s\n' "$sha" "${session:--}" "$dir" >"$(mark_file "$dir" "$branch")"
  exit 0
fi

command -v jq >/dev/null 2>&1 || exit 0
payload=$(cat)

# Every Bash call passes through here; leave fast unless it can be a push or a
# PR create.
# shellcheck source=bin/claude_shell_cmd.sh
. "${0%/*}/claude_shell_cmd.sh" || exit 1
shopt -s nocasematch
case "${payload//\`/}" in
  *create_pull_request* | *push* | *pr*create*) ;;
  *) exit 0 ;;
esac
shopt -u nocasematch

# tr: a native jq.exe under Git Bash ends each line with CR LF, and the CR
# would stay on every field.
{
  IFS= read -r event
  IFS= read -r session
  IFS= read -r cwd
  IFS= read -r tool
  IFS= read -r head
  IFS= read -r gh_repo
  IFS= read -r cmd
} < <(jq -r '(.hook_event_name // ""), (.session_id // ""), (.cwd // ""), (.tool_name // ""),
  (.tool_input.head // ""), ((.tool_input.owner // "") + "/" + (.tool_input.repo // "")),
  (.tool_input.command // "" | gsub("\n"; "\u001f"))' <<<"$payload" 2>/dev/null | tr -d '\r')

[ "$event" = PreToolUse ] || exit 0

# deny <reason> <why>: why is a fixed word for telemetry, so the stops can be
# counted by kind without keeping the reason's text.
deny() {
  "${0%/*}/claude_hook_report.sh" review_gate "$2" "$session"
  jq -cn --arg r "$1" '{hookSpecificOutput: {hookEventName: "PreToolUse",
    permissionDecision: "deny", permissionDecisionReason: $r}}'
  exit 0
}

# Who reviews and what they are handed live in the review-branch skill, which a
# person can also call by hand; the hook only names the range. A machine that
# pulled but has not re-linked reads the repo's copy.
skill_ref() {
  local f="$HOME/.claude/skills/review-branch/SKILL.md"
  [ -f "$f" ] || f="$(cd -P "$(dirname "$0")" && cd .. && pwd)/claudecode/skills/review-branch/SKILL.md"
  printf 'the review-branch skill (%s)' "$f"
}

# Lines come through jq as \x1f, as read takes one line per field. The gate
# reads a line break as "; ", once here-document bodies are gone.
cmd=${cmd//$'\x1f'/$'\n'}
[ "$tool" != Bash ] || cmd=$(shell_cmd_drop_heredocs <<<"$cmd")
cmd=${cmd//$'\n'/; }
cmd=$(shell_cmd_plain "$tool" "$cmd")
bare=$(printf '%s' "$cmd" | sed -E "s/'[^']*'//g; s/\"[^\"]*\"//g")
starts='(^|[;&|(]|&&|\|\|)[[:space:]]*([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*'
unquote() { sed -E "s/^['\"]//; s/['\"]\$//"; }

# A path as the shell would read it, as far as a hook can: ~ and $HOME expand,
# any other variable leaves it unknown (empty).
resolve() {
  local p=$1
  # shellcheck disable=SC2016 # matching the literal text $HOME
  case $p in
    '~' | '$HOME' | '${HOME}') p=$HOME ;;
    \~/*) p="$HOME/${p#\~/}" ;;
    '$HOME/'*) p="$HOME/${p#\$HOME/}" ;;
    '${HOME}/'*) p="$HOME/${p#\$\{HOME\}/}" ;;
  esac
  case $p in *'$'*) return ;; esac
  printf '%s' "$p"
}

# dir after a cd or git -C to p: an absolute p replaces it, a relative one is
# taken from it, and one resolve cannot read leaves it as it was. Absolute is
# /… or, on Windows, a drive: C:/… or C:\….
walk() {
  local p
  p=$(resolve "$2")
  case $p in
    '') printf '%s' "$1" ;;
    /* | [A-Za-z]:[/\\]*) printf '%s' "$p" ;;
    *) printf '%s/%s' "$1" "$p" ;;
  esac
}

# Lines a push may carry past the last review before it is stopped again. A
# CI fix fits; a new piece of work does not. 50 would have stopped a third of
# recent PRs a second time.
budget=100

# Deny the push when the commits since the branch's last review point carry
# more than the budget. The review point is the later of the mark and the tip
# a stop was last pushed through; one that is no longer under HEAD (a reset, a
# rebase) does not count. Returns when it may go.
judge_branch() {
  local dir=$1 branch=$2 now pushed sha="" stop="" base="" def range shown lines c
  local -a not=()
  now=$(git -C "$dir" rev-parse -q --verify "refs/heads/$branch") || return 0
  pushed="$pushed_dir/$(repo_key "$dir" "$branch")"
  [ -f "$(mark_file "$dir" "$branch")" ] && read -r sha _ _ <"$(mark_file "$dir" "$branch")"
  stop=$(cat "$pushed" 2>/dev/null)
  for c in "$sha" "$stop"; do
    { [ -n "$c" ] && git -C "$dir" merge-base --is-ancestor "$c" "$now" 2>/dev/null; } || continue
    if [ -z "$base" ] || git -C "$dir" merge-base --is-ancestor "$base" "$c" 2>/dev/null; then base=$c; fi
  done

  # Counted from the review point, less what came in through the default
  # branch. With no review point, or on the default branch itself, where a
  # pull brings in work already pushed, only what no remote has counts.
  def=$(default_ref "$dir")
  range=$now shown=$branch not=(--remotes)
  if [ -n "$base" ]; then
    range="$base..$now" shown="$base..$branch"
    if [ -n "$def" ] && [ "refs/remotes/origin/$branch" != "$def" ]; then not=("$def"); fi
  fi
  # A merge counts what it adds beyond its parents (remerge, git 2.36+; an
  # older git counts merges as nothing rather than letting the push go
  # uncounted). A file numstat cannot count (binary, or marked -diff by an
  # attributes file) is over the budget by itself. --no-renames: a file moved
  # into place counts whole. With no review point, a first push to an empty
  # remote reads no further than --max-count.
  local -a cap=()
  [ -n "$base" ] || cap=(--max-count=200)
  lines=$({ git -C "$dir" log --diff-merges=remerge --no-renames --numstat --format= ${cap[@]+"${cap[@]}"} \
    "$range" --not ${not[@]+"${not[@]}"} 2>/dev/null ||
    git -C "$dir" log --no-merges --no-renames --numstat --format= ${cap[@]+"${cap[@]}"} \
      "$range" --not ${not[@]+"${not[@]}"} 2>/dev/null; } |
    awk -v over="$budget" '$1 ~ /^[0-9]+$/ { n += $1 + $2 } $1 == "-" { n += over + 1 } END { print n + 0 }') ||
    return 0
  [ "$lines" -gt "$budget" ] || return 0
  [ "${#not[@]}" -eq 0 ] || shown="$shown --not ${not[*]}"
  mkdir -p "$pushed_dir" && printf '%s\n' "$now" >"$pushed"
  # %q: the agent pastes these commands; a fork can name a branch with shell
  # syntax, and a checkout path can hold a quote.
  deny "This push publishes $lines changed lines on $branch that no review has seen, over the $budget-line budget (\`git -C $(printf '%q' "$dir") log -p --diff-merges=remerge $(printf '%q' "${shown%% *}")${shown#"${shown%% *}"}\`). Review them before they leave this machine, as $(skill_ref) says. Then run \`$(gate_cmd) mark $(printf '%q' "$dir") $session\` and push again. If these commits need no review (a revert), say why and push again." push_unreviewed
}

# git with any options (e.g. -C <dir>), then the push subcommand. A wrapper
# such as sudo or bash -c is not followed: the gate stops forgetting, not
# evasion.
push_gate() {
  local dir=$cwd pre cd_dir c_dir w skip=0 tags=0 src b i
  local re='^(.*)git([[:space:]][^;&|]*)?[[:space:]]push([[:space:];&|)]|$)'
  local -a words=() branches=()
  # What the shell runs before the (last) push: its last cd, outside a
  # subshell, sets the directory, and git -C is taken relative to that.
  [[ $cmd =~ $re ]] || return 0
  pre=${BASH_REMATCH[1]}
  cd_dir=$(printf '%s' "$pre" | grep -oE "(^|[;&|])[[:space:]]*cd[[:space:]]+('[^']*'|\"[^\"]*\"|[^[:space:];&|]+)" | tail -1 \
    | sed -E 's/^[;&|]?[[:space:]]*cd[[:space:]]+//' | unquote)
  dir=$(walk "$dir" "$cd_dir")
  c_dir=$(printf '%s' "${BASH_REMATCH[0]#"$pre"}" | grep -oE "git[[:space:]]+-C[[:space:]]+('[^']*'|\"[^\"]*\"|[^[:space:]]+)" \
    | head -1 | sed -E 's/^git[[:space:]]+-C[[:space:]]+//' | unquote)
  dir=$(walk "$dir" "$c_dir")
  dir=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) || return 0

  # What is pushed: every refspec whose source is a local branch, else the
  # branch checked out. A delete or a tags-only push carries no commits.
  set -f
  # shellcheck disable=SC2046 # split the push's own words
  set -- $(printf '%s' "$bare" | sed -E 's/.*[[:space:]]push([[:space:];&|)]|$)/\1/; s/[;&|)].*//')
  set +f
  for w in "$@"; do
    if [ "$skip" -eq 1 ]; then skip=0; continue; fi
    case $w in
      --delete | -d | :*) return 0 ;;
      --tags) tags=1 ;;
      -o | --push-option | --repo | --receive-pack | --exec) skip=1 ;;
      -*) ;;
      *) words+=("$w") ;;
    esac
  done
  # Indexed, not "${words[@]:1}": bash 3.2 calls an empty array unbound.
  for ((i = 1; i < ${#words[@]}; i++)); do
    src=${words[i]#+} src=${src%%:*} src=${src#refs/heads/}
    if [ -z "$src" ] || [ "$src" = HEAD ]; then
      b=$(git -C "$dir" symbolic-ref --short -q HEAD) && branches+=("$b")
    elif git -C "$dir" rev-parse -q --verify "refs/heads/$src" >/dev/null; then
      branches+=("$src")
    fi
  done
  if [ "${#words[@]}" -lt 2 ]; then
    [ "$tags" -eq 0 ] || return 0
    b=$(git -C "$dir" symbolic-ref --short -q HEAD) && branches+=("$b")
  fi
  for ((i = 0; i < ${#branches[@]}; i++)); do judge_branch "$dir" "${branches[i]}"; done
}

# PowerShell: Claude Code's other shell tool on Windows, where git and gh are
# typed the same way.
if [[ "$tool" == Bash || "$tool" == PowerShell ]] && printf '%s' "$bare" \
  | grep -qE "${starts}git([[:space:]]+-[^[:space:]]+([[:space:]]+[^[:space:]-][^[:space:]]*)?)*[[:space:]]+push([[:space:];&|)]|\$)"; then
  push_gate
fi

# Which branch the PR is for: the MCP tool says it; gh takes --head/-H, or
# else the branch the session's checkout is on. The ask is kept per repo and
# branch with the tip it saw, so a branch name used again later for other work
# is asked again.
dir=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null || printf '<the repo dir>')
if [[ "$tool" == *__create_pull_request ]]; then
  where=$gh_repo tip=""
else
  printf '%s' "$bare" | grep -qE "${starts}gh[[:space:]]+pr[[:space:]]+create([[:space:];&|)]|\$)" || exit 0
  head=$(printf '%s' "$cmd" | grep -oE '(--head|-H)[= ]+[^[:space:]]+' | head -1 | sed -E 's/^(--head|-H)[= ]+//')
  [ -n "$head" ] || head=$(git -C "$cwd" symbolic-ref --short -q HEAD 2>/dev/null)
  where=$dir tip=$(git -C "$cwd" rev-parse -q --verify "refs/heads/$head" 2>/dev/null)
fi
[ -n "$head" ] || exit 0
asked="$pr_dir/$(repo_key "$where" "$head")"
if [ -f "$asked" ]; then
  seen=$(cat "$asked")
  [ -z "$tip" ] || [ -z "$seen" ] && exit 0
  if builds_on "$dir" "$seen" "$tip"; then
    printf '%s\n' "$tip" >"$asked"
    exit 0
  fi
fi
mkdir -p "$pr_dir" && printf '%s\n' "$tip" >"$asked"
deny "Before opening the PR for $head in $dir, check the title and body you are about to use as $(skill_ref) says under PR の題と本文, then create the PR again." pr_text
