#!/bin/bash
# Claude Code PreToolUse hook: before the agent publishes text to a public
# GitHub repo (a PR, an issue, a comment, a release), a second model reads
# that text and blocks the call if it gives away the owner's private life —
# employer, home, health, family, hours, private repo names.
#
# Commits and pushes are judged by git itself (git_hook_claude_privacy.sh),
# which knows the repo and the push target; this hook takes them only when
# git will not: --no-verify, or a Git or config without the hook. Then it
# can only read the command text, and judges the session's repo or -C, and
# for a push the remote git would pick.
#
# ★A model and not a word list: any list of what must not be said says it,
#  and lives somewhere it can leak from. The cost is that the judgement is
#  help, not proof: it can miss, and the agent's own care comes first.
# ⚠️ Fails closed: a repo whose visibility GitHub does not answer counts as
#    public, and a review that cannot run or gives no verdict blocks. It
#    applies to Claude only, so the owner can still publish by hand.
#
# Takes a few seconds, and only on a write to a public repo, or to one whose
# visibility GitHub did not answer; every other call
# leaves before the model is asked (latency.md: the wait is the check).
set -uo pipefail
# gh_calls_to's last command, never taken from the environment.
GH_CALLS_OF=""

# gh_method_flags_all_read <call>: 0 when every -X or --method in a gh api
# call names GET or HEAD outright, 1 when any does not (another method, -X
# bundled with other short flags), 2 when it gives none. Every one counts, as
# gh uses the last.
gh_method_flags_all_read() {
  local -a w
  local i m seen=""
  read -ra w <<<"$1"
  for ((i = 0; i < ${#w[@]}; i++)); do
    case ${w[i]} in
      -X | --method) i=$((i + 1)) m=${w[i]:-} ;;
      -X*) m=${w[i]#-X} ;;
      --method=*) m=${w[i]#--method=} ;;
      --*) continue ;;
      -*X*) return 1 ;;
      *) continue ;;
    esac
    seen=1
    case $m in GET | get | HEAD | head) ;; *) return 1 ;; esac
  done
  [ -n "$seen" ] || return 2
}

# gh_api_sends_fields <call>: the call passes a field or a body, alone or
# bundled with other short flags, which makes gh default to POST.
gh_api_sends_fields() {
  local -a w
  local x
  read -ra w <<<"$1"
  for x in "${w[@]}"; do
    case $x in --field* | --raw-field* | --input*) return 0 ;; --*) ;; -*[fF]*) return 0 ;; esac
  done
  return 1
}

# gh_reads_only <command>: every gh call in it only reads, so it publishes
# nothing and the reviewer's minute is spent for nothing. Listed are the reads;
# a subcommand not listed counts as a write, so a new one is still judged. A gh
# this cannot see the start of (after xargs, an env prefix) counts as a write
# too. The command is shell_cmd_read_to output, one word per word gh gets.
gh_reads_only() {
  local call
  gh_calls_to "$1"
  [ "$GH_CALLS_N" -eq "$GH_WORDS" ] || return 1
  while IFS= read -r call; do
    if [[ $call =~ ^gh[[:space:]]+api([[:space:]]|$) ]]; then
      # An expansion the shell does at run time: its words are not known.
      case $call in *'$'*) return 1 ;; esac
      # GET unless a method says otherwise; fields make gh default to POST.
      gh_method_flags_all_read "$call"
      case $? in
        1) return 1 ;;
        2) ! gh_api_sends_fields "$call" || return 1 ;;
      esac
    else
      [[ $call =~ ^gh[[:space:]]+(pr|issue|release)[[:space:]]+([a-z]+) ]] || return 1
      case ${BASH_REMATCH[2]} in view | list | status | diff | checks | checkout | download) ;; *) return 1 ;; esac
    fi
  done <<<"$GH_CALLS"
}

# gh_calls_to <command>: GH_CALLS is each gh call in it from its gh on, one a
# line, GH_CALLS_N how many, and GH_WORDS how many words gh it holds; the same
# command is read once. A lone gh call of plain ASCII, with no other gh and
# nothing that ends a command after its first word, is all one call, which
# needs no grep to tell.
gh_calls_to() {
  # x: so an empty command is a key of its own, not the empty start value.
  [ "${GH_CALLS_OF-}" != "x$1" ] || return 0
  GH_CALLS_OF=x$1 GH_CALLS="" GH_CALLS_N=0 GH_WORDS=0
  local m l rest=${1:3}
  if shell_cmd_ascii "$1" && [[ $1 == gh[\ $'\t']* && $rest != *[\;\&\|\)]* && $rest != *gh* &&
    $1 != *"$SHELL_CMD_NL"* ]]; then
    GH_CALLS=$1 GH_CALLS_N=1 GH_WORDS=1
    return 0
  fi
  # As sed 's/^[;&|(]?[[:space:]]*//' takes each line.
  m=$(grep -oE '(^|[;&|(])[[:space:]]*gh[[:space:]][^;&|)]*' <<<"$1")
  if [ -n "$m" ]; then
    while IFS= read -r l; do
      case $l in [\;\&\|\(]*) l=${l:1} ;; esac
      while [[ $l == [[:space:]]* ]]; do l=${l:1}; done
      GH_CALLS+=$l$'\n'
      [ -z "$l" ] || GH_CALLS_N=$((GH_CALLS_N + 1))
    done <<<"$m"
    REPLY=$GH_CALLS
    shell_cmd_chomp
    GH_CALLS=$REPLY
  fi
  m=$(grep -oE "(^|[^A-Za-z0-9_./$SHELL_CMD_TEXT-])gh[[:space:]]" <<<"$1")
  [ -z "$m" ] || while IFS= read -r l; do GH_WORDS=$((GH_WORDS + 1)); done <<<"$m"
}

# repo_words <text>: "owner repo" for each repo gh would read from it: an API
# path (repos/OWNER/REPO, or a full URL to one), and -R/--repo or GH_REPO
# (a scheme and HOST/ before OWNER/REPO are dropped).
repo_words() {
  # Nothing to find without one of these: as grep finding nothing.
  case $1 in *repos/* | *-R* | *--repo* | *GH_REPO=*) ;; *) return 1 ;; esac
  grep -oE '[[:space:]](https://[^/[:space:]]+)?/?repos/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+' <<<"$1" |
    sed -E 's#^[[:space:]](https://[^/]+)?/?repos/##; s#/# #'
  repo_flags "$1"
}

# repo_flags <text>: in repo_words, those of -R/--repo and GH_REPO; "? ?", which
# counts as public, for one that is no OWNER/REPO, as when the shell fills it in.
repo_flags() {
  grep -oE '((^|[[:space:]])(-R[[:space:]=]*|--repo[[:space:]=]+)|GH_REPO=)[^[:space:];&|()]+' <<<"$1" |
    sed -E 's#^[[:space:]]*(-R[[:space:]=]*|--repo[[:space:]=]+|GH_REPO=)##; s#^[a-z]+://##; s#/+$##
      s#^[^/]*\.[^/]*/([^/]+/[^/]+)$#\1#; s#/# #
      /^[A-Za-z0-9_.-]+ [A-Za-z0-9_.-]+$/!s/.*/? ?/'
}

# url_repos <text>: "owner repo" of each github.com PR or issue URL in it.
url_repos() {
  case $1 in *github.com/*) ;; *) return 1 ;; esac
  grep -oE 'github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/(pull|issues)/' <<<"$1" |
    sed -E 's#^github\.com/##; s#/(pull|issues)/$##; s#/# #'
}

# gh_write_targets <command> <default>: "owner repo" for each gh call in it
# that writes: the repo its API path names, else its -R, else the default (the
# checkout's). When a gh cannot be lined up with its call (after xargs, an env
# prefix), every repo named anywhere counts, and the default too.
gh_write_targets() {
  local call calls t
  gh_calls_to "$1"
  calls=$GH_CALLS
  if [ "$GH_CALLS_N" -ne "$GH_WORDS" ]; then
    printf '%s\n' "$2"
    repo_words " $1"
  fi
  while IFS= read -r call; do
    if [ -z "$call" ] || gh_reads_only "$call"; then continue; fi
    # Only gh api reads a repo from its words; a title or body may name one.
    t=""
    [[ $call =~ ^gh[[:space:]]+api[[:space:]] ]] && t=$(repo_words "$call" | head -n 1)
    case $call in *-R* | *--repo*) [ -n "$t" ] || t=$(repo_flags "$call") ;; esac
    printf '%s\n' "${t:-$2}"
    # A PR or issue named by URL is in that repo. Text may name one too, so it
    # adds a repo to judge and never takes one away.
    [[ $call =~ ^gh[[:space:]]+api[[:space:]] ]] || url_repos "$call"
  done <<<"$calls"
}

# gh_dirs_to <command> <cwd>: REPLY is the directory each gh call in it runs
# in, one a line: read by git_subs_to, which follows cd, with each gh that starts
# a command, or that another command runs, taken for a git subcommand of that
# name. GIT_SUBS_LOST as it sets it.
gh_dirs_to() {
  local w d dirs="" as_git="" at=start
  local -a words=()
  read -ra words <<<"$1"
  for w in ${words[@]+"${words[@]}"}; do
    case $w in
      ';' | '&' | '&&' | '|' | '|&' | '||' | '(' | ')' | '{' | '}' | ';;' | ';&' | ';;&') at=start ;;
      gh) [ -z "$at" ] || as_git+=" git"; at="" ;;
      [A-Za-z_]*=*) ;;
      command | doas | env | exec | nice | nohup | stdbuf | sudo | time | timeout | xargs) [ -z "$at" ] || at=run ;;
      # Of a command that runs another: an option, its value, or how long.
      -*) [ "$at" != run ] || at=value ;;
      [0-9]*) [ "$at" = run ] || [ "$at" = value ] && at=run || at="" ;;
      *) [ "$at" = value ] && at=run || at="" ;;
    esac
    as_git+=" $w"
  done
  git_subs_to "$as_git" "$2" gh
  while IFS=$'\t' read -r _ d _; do
    [ -z "$d" ] || dirs+=$d$'\n'
  done <<<"$GIT_SUBS"
  REPLY=${dirs:-$2}
  shell_cmd_chomp
}

# gh_default_targets <command> <cwd> <dirs>: "owner repo" of each repo gh may
# write to when its words name none, after gh_dirs_to: the origin of the session's
# checkout and of each directory a gh runs in, and what the command sets GH_REPO
# to. "? ?", which counts as public, for a gh whose directory or GH_REPO is not
# known, or whose directory has no origin owner_repo reads; the session's own
# directory, when no gh runs there, adds nothing then.
gh_default_targets() {
  local d w seen=$'\n'
  local -a words=()
  [ -z "$GIT_SUBS_LOST" ] || printf '? ?\n'
  read -ra words <<<"$1"
  for w in ${words[@]+"${words[@]}"}; do
    # shellcheck disable=SC2016 # PowerShell's spelling of it
    case ${w#'$env:'} in
      GH_REPO=?*) repo_flags "${w#'$env:'}" ;;
      GH_REPO | GH_REPO=) printf '? ?\n' ;;
    esac
  done
  while IFS= read -r d; do
    [[ $seen != *$'\n'"$d"$'\n'* ]] || continue
    seen+=$d$'\n'
    owner_repo_to "$(git -C "$d" remote get-url origin 2>/dev/null)"
    if [ -n "$REPLY" ]; then
      printf '%s\n' "$REPLY"
    elif [[ $'\n'$3$'\n' == *$'\n'"$d"$'\n'* ]]; then
      printf '? ?\n'
    fi
  done <<<"$2"$'\n'"$3"
}

# push_url_rewrite <root> <word> <dir>: for a word no remote has, a URL or
# a path typed in its place, that, as git first rewrites it by the longest
# url.<base>.pushInsteadOf it starts with, else by insteadOf. Nothing for a
# word that is neither: a bare name no remote has may be one the command
# adds. A path is one that says so (/, ./, ../) or a name with a / that
# exists from <dir>, where the push runs.
push_url_rewrite() {
  case $2 in
    *:* | /* | ./* | ../*) ;;
    */*) [ -e "$3/$2" ] || return 0 ;;
    *) return 0 ;;
  esac
  local key k v best base
  for key in pushinsteadof insteadof; do
    best="" base=""
    while read -r k v; do
      if [[ $2 == "$v"* ]] && [ "${#v}" -gt "${#best}" ]; then best=$v base=${k#url.} base=${base%."$key"}; fi
    done < <(git -C "$1" config --get-regexp "^url\..*\.$key\$" 2>/dev/null)
    [ -z "$best" ] || { printf '%s\n' "$base${2#"$best"}"; return; }
  done
  printf '%s\n' "$2"
}

# push_targets_to <root> <remote> <dir>: REPLY is "owner repo" of each repo
# a push sends to, a line each, for each URL git pushes the remote to; "? ?",
# which counts as public, where the hook cannot place it: a remote the shell
# picks at run time or no config names, or a URL that names GitHub in a shape
# owner_repo cannot read.
push_targets_to() {
  local urls url t all=""
  REPLY='? ?'
  [ -n "$1" ] && [ -n "$2" ] || return 0
  # git remote get-url prints nothing when it fails.
  urls=$(git -C "$1" remote get-url --push --all "$2" 2>/dev/null) ||
    urls=$(push_url_rewrite "$1" "$2" "$3")
  [ -n "$urls" ] || return 0
  while IFS= read -r url; do
    owner_repo_to "$url"
    t=$REPLY
    if [ -z "$t" ] && [[ $(tr '[:upper:]' '[:lower:]' <<<"$url") == *github* ]]; then t='? ?'; fi
    all+=$t$'\n'
  done <<<"$urls"
  REPLY=$all
  shell_cmd_chomp
}

# pushed_text <pushes>: for each push (see collect), the commits of each
# branch it sends that the remote's tracking refs do not show it has; all of
# the branch when it has none, as with a remote never fetched or a URL, or
# when it pushes somewhere other than it fetches from, which is what those
# refs track.
pushed_text() {
  local pkind proot r rest pdir b tags
  local -a not=() refs=()
  while IFS=$'\x1c' read -r pkind proot r rest pdir; do
    [ -n "$proot" ] || continue
    not=()
    if [ -n "$r" ] && [ -n "$(git -C "$proot" for-each-ref --count=1 --format=x "refs/remotes/$r/")" ] &&
      [ "$(git -C "$proot" remote get-url --push --all "$r" 2>/dev/null)" = \
        "$(git -C "$proot" remote get-url --all "$r" 2>/dev/null)" ]; then
      not=(--not "--remotes=$r")
    fi
    # Tags as they are; branches by name. Neither read
    # (a commit, a ref this cannot place): HEAD. One log for all of them, so
    # commits they share are read once and its cap holds for the push.
    git_push_tags_to "$rest" "$proot"
    tags=$REPLY
    refs=()
    while IFS= read -r b; do
      [ -z "$b" ] || refs+=("$b")
    done <<<"$tags"
    git_push_branches_to "$rest" "$proot"
    [ -z "$REPLY" ] || while IFS= read -r b; do
      refs+=("refs/heads/$b")
    done <<<"$REPLY"
    [ "${#refs[@]}" -gt 0 ] || refs=(HEAD)
    section_head "commits to push"
    # No commit to show is no failure: grep -v finding no line returns 1.
    (cd "$proot" && commits_text "${refs[@]}" ${not[@]+"${not[@]}"}) || true
  done <<<"$1"
}

# follows_tags <words after push> <dir> <command>: the push adds the annotated
# tags its commits have: by the last option that says, in any spelling of it git
# takes, else by config, where one the command sets counts as on.
follows_tags() {
  local w said=""
  local -a words=()
  read -ra words <<<"$1"
  for w in ${words[@]+"${words[@]}"}; do
    case $w in --fol*) said=1 ;; --no-fol*) said=0 ;; esac
  done
  [ -z "$said" ] || { [ "$said" = 1 ]; return; }
  case $3 in *[Pp][Uu][Ss][Hh].[Ff][Oo][Ll][Ll][Oo][Ww][Tt][Aa][Gg][Ss]*) return 0 ;; esac
  [ "$(git -C "$2" config --type=bool push.followTags 2>/dev/null)" = true ]
}

# pushed_tags <pushes> <command>: the name of each tag those pushes send, and the
# messages of the annotated ones. Which ones --follow-tags adds depends on what the remote has, so all count.
pushed_tags() {
  local proot rest tags
  while IFS=$'\x1c' read -r _ proot _ rest _; do
    [ -n "$proot" ] || continue
    git_push_tags_to "$rest" "$proot"
    tags=$REPLY
    # A tag's name is published too, and a lightweight one has nothing else.
    # shellcheck disable=SC2086 # one ref per line, and a ref has no space
    [ -z "$tags" ] || git -C "$proot" for-each-ref --count=100 --sort=-creatordate --format='%(refname)' $tags
    ! follows_tags "$rest" "$proot" "$2" || tags=refs/tags/
    [ -n "$tags" ] || continue
    # shellcheck disable=SC2086 # one ref per line, and a ref has no space
    git -C "$proot" for-each-ref --format='%(objectname)' $tags | (cd "$proot" && tag_messages 100)
  done <<<"$1"
  return 0
}

# section_file <file>: it under its name; 1 when there is none to read.
section_file() {
  # shellcheck disable=SC2094 # the name is only a heading; nothing writes $1
  [ -f "$1" ] && [ -r "$1" ] && section "$(basename "$1")" <"$1"
}

# any_public <targets>: one of those "owner repo" lines is public, or "? ?".
any_public() {
  local owner repo
  while read -r owner repo; do
    [ "$owner" != '?' ] || return 0
    [ -z "$repo" ] || ! is_public "$owner" "$repo" || return 0
  done <<<"$1"
  return 1
}

# gh_public_writes_to <command> <cwd>: in collect, gh_public is each gh call that
# writes to a public repo, one a line, or the whole command where its calls cannot
# be told apart; gh_dirs is where they run.
gh_public_writes_to() {
  local default call calls
  gh_dirs_to "$1" "$2"
  gh_dirs=$REPLY
  default=$(gh_default_targets "$1" "$2" "$gh_dirs")
  gh_calls_to "$1"
  calls=$GH_CALLS
  [ "$GH_CALLS_N" -eq "$GH_WORDS" ] || calls=$1
  while IFS= read -r call; do
    ! any_public "$(gh_write_targets "$call" "$default")" || gh_public+=$call$'\n'
  done <<<"$calls"
}

# same_repo <checkout> <checkout>: they are one repo, or worktrees of one.
same_repo() {
  [ "$1" != "$2" ] || return 0
  [ "$(repo_common_dir "$1")" = "$(repo_common_dir "$2")" ]
}
repo_common_dir() {
  cd "$1" && cd "$(git rev-parse --git-common-dir)" && pwd -P
}

# text_files <option> <words> <dirs>: each file those words name with -F or
# <option>, looked for in each directory. 1, and says so, for one that cannot be
# read: its text would go out unreviewed. Not for stdin, a process substitution
# (\x1e), or a file the command writes itself, whose text is in the command where
# the command holds it.
text_files() {
  local raw f d found
  while IFS= read -r raw; do
    case $raw in '' | - | /dev/stdin | $'\x1e') continue ;; esac
    resolve_to "$raw"
    f=${REPLY:-${raw//$'\x1f'/ }} found=""
    case $f in
      /* | [A-Za-z]:[/\\]*) ! section_file "$f" || found=1 ;;
      *)
        while IFS= read -r d; do
          ! section_file "$d/$f" || found=1
        done < <(sort -u <<<"$3")
        ;;
    esac
    if [ -z "$found" ] && ! cmd_writes "$raw"; then
      echo "Not reviewed: $f, which this command publishes, could not be read. Write it in an earlier command." >&2
      return 1
    fi
  done < <(grep -oE "(^|[[:space:]])($1|-F)[[:space:]=]+[^[:space:];&|]+" <<<"$2" |
    sed -E "s/^[[:space:]]*($1|-F)[[:space:]=]+//")
  return 0
}

# cmd_writes <name>: the command in collect sends output to a file of that name.
cmd_writes() {
  local w next=""
  local -a words=()
  read -ra words <<<"$cmd"
  for w in ${words[@]+"${words[@]}"}; do
    [ -z "$next" ] || [ "$w" != "$1" ] || return 0
    case $w in
      tee | *'>' | '>|') next=1 ;;
      -a) ;;
      *'>'*) [ "${w##*>}" != "$1" ] || return 0 ;;
      *) next="" ;;
    esac
  done
  return 1
}

# publish_text: in collect, the command and what its commit, pushes and gh
# writes send, but for the tags' messages.
publish_text() {
  local d rest
  section_head "command"
  printf '%s\n' "$ran"
  # The body a PR, an issue or a release reads from a file, looked for in the
  # session's directory and in each one a gh runs in. Before what git publishes,
  # whose size could push it past what the reviewer reads. gh api's -F is a field.
  text_files --body-file "$(grep -oE 'gh[[:space:]]+(pr|issue|release)[[:space:]][^;&|)]*' <<<"$gh_public")" \
    "${cwd:-.}$SHELL_CMD_NL$gh_dirs" || return 1
  if [ -n "$commit" ]; then
    git_subs_to "$cmd" "${cwd:-.}" commit
    while IFS=$'\t' read -r _ d rest; do
      [ "$d" = "$commit_dir" ] || [ "$(git -C "$d" rev-parse --show-toplevel 2>/dev/null)" = "$root" ] || continue
      text_files --file "$rest" "$d" || return 1
    done <<<"${GIT_SUBS%"$SHELL_CMD_NL"}"
    # Against HEAD, not only the index: `git add x && git commit` arrives as
    # one command, before x is staged.
    section_head "change to commit"
    git -C "$root" diff --no-color --no-ext-diff HEAD 2>/dev/null | grep '^[+@]'
    section_head "untracked files"
    (cd "$root" && git ls-files -z --others --exclude-standard | xargs -0 -r head -c 20000 2>/dev/null)
  fi
  # Beside a commit too: a push carries what is already committed.
  pushed_text "$pushes"
  return 0
}

# collect: print the text this call would publish; exit 0 when it publishes
# nothing to a public repo.
collect() {
  local payload=$1 tool ran cmd cwd root="" owner repo
  local ran_read=""
  if shell_cmd_json "$payload" cr:.tool_name cr:.cwd .tool_input.command; then
    tool=${SHELL_CMD_JSON[0]} cwd=${SHELL_CMD_JSON[1]} ran=${SHELL_CMD_JSON[2]} ran_read=1
  else
    shell_cmd_json_one "$payload" cr:.tool_name
    tool=$REPLY
    shell_cmd_json_one "$payload" cr:.cwd
    cwd=$REPLY
  fi

  # PowerShell: Claude Code's other shell tool on Windows, where git and gh
  # are typed the same way.
  if [ "$tool" != Bash ] && [ "$tool" != PowerShell ]; then
    # A GitHub write names its repo; reads say nothing.
    case "$tool" in
      mcp__*github*__get_* | mcp__*github*__list_* | mcp__*github*__search_* | mcp__*github*__*_read) exit 0 ;;
      mcp__*github*) ;;
      *) exit 0 ;;
    esac
    owner=$(jq -r '.tool_input.owner // empty' <<<"$payload" | tr -d '\r')
    repo=$(jq -r '.tool_input.repo // empty' <<<"$payload" | tr -d '\r')
    [ -n "$owner" ] && [ -n "$repo" ] && is_public "$owner" "$repo" || exit 0
    # The reviewer reads only what can be prose: the merge fields are a number,
    # a SHA and a method, and judged alone they were flagged. A call left with
    # no text publishes nothing to judge.
    local prose
    prose=$(jq -c '.tool_input | del(.owner, .repo, .pullNumber, .expectedHeadSha, .merge_method)
      | select([.. | strings | select(test("\\S"))] | length > 0)' <<<"$payload" 2>/dev/null | tr -d '\r')
    [ -n "$prose" ] || exit 0
    printf '%s\n' "$prose" | section "$tool"
    return
  fi

  if [ -z "$ran_read" ]; then
    shell_cmd_json_one "$payload" .tool_input.command
    ran=$REPLY
  fi
  # cmd is for matching; the reviewer reads what runs.
  shell_cmd_read_to "$tool" "$ran"
  cmd=$REPLY
  local starts='(^|[;&|(]|&&|\|\|)[[:space:]]*([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*'
  # has_git_sub <sub>: the command runs git <sub> (commit, push).
  has_git_sub() {
    git_subs_to "$cmd" "${cwd:-.}" "$1"
    [ -n "$GIT_SUBS" ]
  }
  local commit="" commit_dir="" pushes="" gh=""
  ! has_git_sub commit || commit=1
  if shell_cmd_grep_q "${starts}gh[[:space:]]+(pr|issue|release|api)[[:space:]]" "$cmd" &&
    ! gh_reads_only "$cmd"; then
    gh=1
  fi

  # pushes: a line for each push in the command, which may leave from
  # different repos to different remotes: git or ? (git_subs_to), its repo, its
  # remote, its words after push and its directory, apart by \x1c. The repo
  # is empty where it runs in none; the remote is empty where git_subs_to is
  # unsure of the push, the shell picks it at run time, or the command sets
  # git's config or repo in its environment. Those are judged, and not left
  # to git's hook.
  local pkind pdir prest proot r overridden=""
  [[ $cmd =~ GIT_(CONFIG|DIR) ]] && overridden=1
  git_subs_to "$cmd" "${cwd:-.}" push
  [ -z "$GIT_SUBS" ] || while IFS=$'\t' read -r pkind pdir prest; do
    proot=$(git -C "$pdir" rev-parse --show-toplevel 2>/dev/null)
    [ -n "$proot" ] || [ "$pkind" = '?' ] || continue
    r=""
    [ -n "$overridden" ] || [ "$pkind" = '?' ] || { git_push_remote_to "$prest" "$proot"; r=$REPLY; }
    pushes+="$pkind"$'\x1c'"$proot"$'\x1c'"$r"$'\x1c'"$prest"$'\x1c'"$pdir"$'\n'
  done <<<"${GIT_SUBS%"$SHELL_CMD_NL"}"

  if [ -n "$commit" ]; then
    git_sub_dir_to "$cmd" "${cwd:-.}" commit
    commit_dir=$REPLY
    root=$(git -C "$commit_dir" rev-parse --show-toplevel 2>/dev/null)
    # In no repo it makes no commit, and hides no push after it.
    [ -n "$root" ] || commit=""
  fi
  # Left to git when every commit and push in the command reaches git's hook
  # for it untouched, in the repo it runs in; otherwise judged here, from the
  # text. Options are read with their quotes taken off, not dropped:
  # '--no-verify' still skips hooks. .gitconfig runs the hook from ~/bin, and
  # does nothing where that is missing.
  if [ -n "$commit$pushes" ] && [ -x "$HOME/bin/git_hook_claude_privacy.sh" ] && ! git_hooks_tampered "$cmd"; then
    local judge_here=""
    if [ -n "$commit" ]; then
      git_skips_hooks "$cmd" commit && judge_here=1
      git_config_hook_runs "$root" git_hook_claude_privacy.sh commit-msg enabled || judge_here=1
    fi
    if [ -n "$pushes" ]; then
      git_skips_hooks "$cmd" push && judge_here=1
      while IFS=$'\x1c' read -r pkind proot r prest pdir; do
        [ -n "$pkind" ] || continue
        [ -n "$proot" ] && [ -n "$r" ] && git_config_hook_runs "$proot" git_hook_claude_privacy.sh pre-push enabled ||
          judge_here=1
      done <<<"$pushes"
    fi
    [ -n "$judge_here" ] || commit="" pushes=""
  fi
  # What is left is judged here, each part by its own destination: only one bound
  # for a public repo is read. The command is one text, and is read whole.
  local public_pushes="" pushed_public=""
  while IFS=$'\x1c' read -r pkind proot r prest pdir; do
    [ -n "$pkind" ] || continue
    push_targets_to "$proot" "$r" "$pdir"
    any_public "$REPLY" || continue
    public_pushes+="$pkind"$'\x1c'"$proot"$'\x1c'"$r"$'\x1c'"$prest"$'\x1c'"$pdir"$'\n'
    # One git_subs_to cannot place may leave from the commit's repo.
    if [ -n "$commit" ] &&
      { [ "$pkind" = '?' ] || [ -z "$proot" ] || same_repo "$proot" "$root"; }; then
      pushed_public=1
    fi
  done <<<"$pushes"
  pushes=$public_pushes
  # A commit goes to its repo's origin, and where a push beside it sends it.
  if [ -n "$commit" ] && [ -z "$pushed_public" ]; then
    any_public "$(owner_repo "$(git -C "$root" remote get-url origin 2>/dev/null)")" || commit=""
  fi
  local gh_dirs="" gh_public=""
  [ -z "$gh" ] || gh_public_writes_to "$cmd" "${cwd:-.}"
  [ -n "$commit$pushes$gh_public" ] || exit 0

  # Capped here, so the reviewer's limit falls on each part and not on the last.
  local text tags
  text=$(publish_text) || exit 1
  tags=$(pushed_tags "$pushes" "$cmd") || exit 1
  review_text "$text" "$tags"
}

payload=$(cat) || exit 0
# Every Bash call reaches this; leave before forking jq when it cannot matter.
# shellcheck source=bin/claude_shell_cmd.sh
. "${0%/*}/claude_shell_cmd.sh" || exit 1
# shellcheck source=bin/claude_privacy_lib.sh
. "${0%/*}/claude_privacy_lib.sh" || exit 1
shell_cmd_squeeze "$payload"
shopt -s nocasematch
case "$REPLY" in *git*commit* | *git*push* | *gh\ * | *gh.exe* | *mcp__*github*) ;; *) exit 0 ;; esac
shopt -u nocasematch
# collect exits 0 whenever it has read the call; anything else is a review
# that could not run.
if text=$(collect "$payload"); then
  privacy_verdict <<<"$text" && exit 0
else
  privacy_unreviewed
fi
"${0%/*}/claude_hook_report.sh" privacy_check private_text \
  "$(jq -r '.session_id // empty' <<<"$payload" 2>/dev/null | tr -d '\r')"
exit 2
