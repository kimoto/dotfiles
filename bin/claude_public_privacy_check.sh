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
# ⚠️ Fails closed: a repo counts as public when GitHub does not answer its
#    visibility, or the command does not show which it is; text that cannot be
#    read here, and a review that cannot run or gives no verdict, block. It
#    applies to Claude only, so the owner can still publish by hand.
#
# Takes a few seconds, and only on a write to a public repo, or to one whose
# visibility GitHub did not answer; every other call
# leaves before the model is asked (latency.md: the wait is the check).
set -uo pipefail

# gh_calls_to <command> <cwd>: GH_CALLS is a line for each gh call in it: the
# directory it runs in, a tab and its words after gh; GH_LOST is 1 when one runs
# where the check cannot tell. They are read by git_subs_to, which follows cd, with
# each gh that starts a command, or that another command runs, taken for a git
# subcommand of that name. A gh further in, as behind a command this does not know,
# is one when a write may follow it. The command is shell_cmd_read_to output, one
# word per word gh gets, with GH_TOP for $(git rev-parse --show-toplevel): a path to
# where that runs, which is in the same repo.
GH_TOP=./.
gh_calls_to() {
  local w i d rest as_git="" at=start moves="" base="" to
  local worktree=' git( -C ([^ ]+))? worktree$'
  local -a words=()
  GH_CALLS=""
  read -ra words <<<"$1"
  for ((i = 0; i < ${#words[@]}; i++)); do
    w=${words[i]}
    # moves: a word that names the top of a checkout (GH_TOP), or a worktree added here,
    # a tab and a directory of the same repo, a line each. A cd to that word goes there:
    # the worktree is not made yet, and only the shell knows the other.
    case $w in
      [A-Za-z_]*="$GH_TOP") moves+="\$${w%%=*}"$'\t.\n'"\${${w%%=*}}"$'\t.\n' ;;
      add) [[ ! $as_git =~ $worktree ]] || base=${BASH_REMATCH[2]:-.} ;;
      ';' | '&' | '&&' | '|' | '||' | ')') base="" ;;
      -*) ;;
      *) [ -z "$base" ] || { to=${w#./} to=${to%/} moves+=${to:-.}$'\t'$base$'\n'; } ;;
    esac
    if [[ ${words[i - (i > 0)]} == cd || ${words[i - (i > 0)]} == pushd ]]; then
      # A directory under the top, not found from here, is still in that repo.
      case $w in "$GH_TOP" | "$GH_TOP"/*) [ -d "$2/$w" ] || w=. ;; esac
      while IFS=$'\t' read -r to d; do
        case ${w#./} in "$to" | "$to"/*) [ -z "$to" ] || { w=$d; break; } ;; esac
      done <<<"$moves"
    fi
    case $w in
      ';' | '&' | '&&' | '|' | '|&' | '||' | '(' | ')' | '{' | '}' | ';;' | ';&' | ';;&') at=start ;;
      gh | */gh)
        case ${words[i + 1]-} in
          api | gist | issue | label | pr | project | release | repo | workflow | -R* | --repo*) at=run ;;
        esac
        [ -z "$at" ] || w="git gh"
        at=""
        ;;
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
  GH_LOST=$GIT_SUBS_LOST
  while IFS=$'\t' read -r _ d rest; do
    # The same call twice publishes the same.
    [[ -z $d || $'\n'$GH_CALLS == *$'\n'"$d"$'\t'"$rest"$'\n'* ]] || GH_CALLS+=$d$'\t'$rest$'\n'
  done <<<"$GIT_SUBS"
}

# option_to <word> <next word> <flags>: OPT is the option in that word and VAL its
# value: from the word itself, else the next one, and OPT_NEXT is then 1. Short
# options bundle: those in <flags> take no value, and the first that is not there
# takes what follows it. OPT is empty when all are flags.
option_to() {
  local s
  OPT="" VAL="" OPT_NEXT=""
  case $1 in
    --*=*) OPT=${1%%=*} VAL=${1#*=} ;;
    --*) OPT=$1 VAL=$2 OPT_NEXT=1 ;;
    *)
      s=${1#-}
      while [ -n "$s" ] && [[ $3 == *"${s:0:1}"* ]]; do s=${s:1}; done
      [ -n "$s" ] || return 0
      OPT=-${s:0:1} VAL=${s:1}
      VAL=${VAL#=}
      [ "${#s}" -gt 1 ] || VAL=$2 OPT_NEXT=1
      ;;
  esac
}

# input_to <word> <next word>: 0 when that word redirects, which is none of the
# command's own; OPT_NEXT is 1 when it takes the next one too. INPUT becomes what
# stdin is read from, a file, or $'\x1e' for text the command holds.
input_to() {
  OPT_NEXT=""
  case $1 in
    '<<' | '<<-' | '<<<') INPUT=$'\x1e' OPT_NEXT=1 ;;
    '<'* | [0-9]'<'*) INPUT=${1#*<} ;;
    '>'* | [0-9]'>'* | '&>'* | '*>'*) ;;
    *) return 1 ;;
  esac
}

# gh_repo_to <text>: REPLY is "owner repo" of what -R, GH_REPO or an argument names:
# OWNER/REPO, HOST/OWNER/REPO or a URL of it or of something in it; "? ?", which
# counts as public, for anything else, as when the shell fills it in.
gh_repo_to() {
  local r=$1
  case $1 in
    *://*)
      r=${1#*://} r=${r#*/}
      [[ $r =~ ^[^/]+/[^/?#]+ ]] && r=${BASH_REMATCH[0]}
      ;;
    *.*/*/*) r=${1#*/} ;;
  esac
  REPLY=""
  case $r in *[!A-Za-z0-9_./-]*) ;; *) owner_repo_to "https://github.com/$r" ;; esac
  REPLY=${REPLY:-? ?}
}

# gh_api_target_to <endpoint>: REPLY is "owner repo" of the repo a gh api path is in,
# empty for the checkout's ({owner}/{repo}), "? ?" for one that names none: a gist,
# graphql, a repo by its number, or a path the shell fills in.
gh_api_target_to() {
  local p=$1
  case $p in *://*) p=${p#*://} p=${p#*/} ;; esac
  p=${p#/}
  case $p in
    'repos/{owner}/{repo}'*) REPLY="" ;;
    repos/*/*) gh_repo_to "https://api.github.com/${p#repos/}" ;;
    *) REPLY='? ?' ;;
  esac
}

# graphql_writes <fields> <unread> <dir> <words after gh>: in gh_call_to, that graphql
# call may publish text: a mutation with an argument or a field that holds some, or a query that cannot be
# read beside such a field. <unread> is query when the shell fills that in, all for an
# --input. GH_TARGETS gains the repo of each URL in it.
graphql_writes() {
  local text=$1 unread=$2 f files=$GH_FILES
  local names='body|title|description|text|message|headline|comment|note|readme|summary' holds=""
  local after=$'[]"\\[:space:]\x1f]*[:=]' mutation='mutation([^A-Za-z0-9-]|$)'
  local url='https?://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+'
  local -a words=()
  local known=1
  [ -z "$GH_LOST" ] || known=""
  if [ "$unread" = query ]; then
    # What fills it in may stand elsewhere in the command, or in a file it names.
    text+=$'\n'$ran
    read -ra words <<<"$cmd"
    for f in "${words[@]}"; do
      case $f in *.graphql | *.gql) place_to "${f#<}" "$3" "$known" ;; *) continue ;; esac
      [ ! -f "$REPLY" ] || files+=$REPLY$'\n'
    done
    GH_FILES=$files
  fi
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    [ "$f" != - ] || f=$INPUT
    if [ "$f" = $'\x1e' ] || cmd_writes "$f"; then text+=$'\n'$ran; continue; fi
    if [ -z "$f" ] && [ "$unread" != all ]; then
      # Piped in: it may be in the command, in a file, or neither.
      text+=$'\n'$ran$'\n'$(fed_text "gh $4" "$3" "$known" 2>/dev/null)
      unread=query
      continue
    fi
    place_to "$f" "$3" "$known"
    if [ -f "$REPLY" ] && [ -r "$REPLY" ]; then
      privacy_read_file "$REPLY"
      text+=$'\n'$REPLY
    elif [ "$unread" = all ]; then
      return 0
    else
      unread=query
    fi
  done <<<"$files"
  # Their names in any case: commitBody, displayName.
  shopt -s nocasematch
  if [[ $text =~ $mutation ]]; then
    [[ ! $text =~ ($names|name)$after ]] || holds=1
  elif [ "$unread" = query ]; then
    # A read has a name too, that of its repo.
    [[ ! $1 =~ ($names)$after ]] || holds=1
  fi
  shopt -u nocasematch
  [ -n "$holds" ] || return 1
  while [[ $text =~ $url ]]; do
    text=${text#*"${BASH_REMATCH[0]}"}
    gh_repo_to "${BASH_REMATCH[0]}"
    GH_TARGETS+=$REPLY$'\n'
  done
}

# gh_call_to <words after gh> <dir>: what that call, run there, does. GH_WRITES is 1 unless it is known
# to publish no text: listed are the reads, so a subcommand not listed is judged.
# GH_TARGETS is "owner repo" of each repo it names, a line each, and GH_DEFAULT is 1
# when it writes to the one gh picks for the checkout. GH_FILES is each file it
# publishes, a line each, - for stdin, which GH_INPUT redirects. GH_PUSHES is the
# directory of a repo it also pushes. GH_OPENS is 1 when it makes a repo public.
gh_call_to() {
  local group="" sub="" flags="" i w method="" sent="" unread="" fields="" hidden="" push=""
  local -a words=() args=()
  GH_WRITES="" GH_TARGETS="" GH_DEFAULT="" GH_FILES="" GH_INPUT="" GH_PUSHES="" GH_OPENS=""
  local INPUT="" OPT VAL OPT_NEXT source=.
  read -ra words <<<"$1"
  for ((i = 0; i < ${#words[@]}; i++)); do
    w=${words[i]}
    if input_to "$w"; then
      [ -z "$OPT_NEXT" ] || i=$((i + 1))
      continue
    fi
    case $w in
      -?*) ;;
      *)
        if [ -z "$group" ]; then
          group=$w
          # The short options that take no value, in most of its subcommands; any other
          # is taken to have one.
          case $group in
            pr | issue | release) flags=acdefmprsw ;;
            gist) flags=pw ;;
            api) flags=i ;;
          esac
        elif [ "$group" != api ] && [ -z "$sub" ]; then
          sub=$w
        else
          args+=("$w")
        fi
        continue
        ;;
    esac
    option_to "$w" "${words[i + 1]-}" "$flags"
    case $group:$OPT in
      *:) continue ;;
      *:--help) return 0 ;;
      api:-X | api:--method)
        case $VAL in GET | get | HEAD | head) method=${method:-reads} ;; *) method=writes ;; esac
        ;;
      api:-[fF] | api:--field | api:--raw-field | workflow:-F | workflow:--field)
        sent=1 fields+=" $VAL"
        case $VAL in
          query=*'$'*) unread=${unread:-query} ;;
          private=false | visibility=public) GH_OPENS=1 ;;
        esac
        case $OPT:${VAL#*=} in -F:@* | --field:@*) GH_FILES+=${VAL#*=@}$'\n' ;; esac
        ;;
      api:--input) sent=1 unread=all GH_FILES+=$VAL$'\n' ;;
      api:-[Hpqt] | api:--header | api:--jq | api:--template | api:--cache | api:--hostname | api:--preview) ;;
      *:-R | *:--repo) gh_repo_to "$VAL"; GH_TARGETS+=$REPLY$'\n' ;;
      gist:-a | gist:--add) GH_FILES+=$VAL$'\n' ;;
      repo:-s | repo:--source) source=$VAL ;;
      repo:--push) push=1 OPT_NEXT="" ;;
      repo:--visibility) [ "$VAL" != public ] || GH_OPENS=1 ;;
      repo:--private | repo:--internal) hidden=1 OPT_NEXT="" ;;
      *:-F | *:--body-file | *:--notes-file) GH_FILES+=$VAL$'\n' ;;
      # Text, whatever it starts with.
      *:-[bnt] | *:--body | *:--notes | *:--title | *:--subject | *:--comment | *:--desc | *:--description) ;;
      repo:--homepage | gist:--filename) ;;
      *:-?) case $VAL in -?*) OPT_NEXT="" ;; esac ;;
      # May be a flag, so the word after it is read too; before the subcommand gh
      # itself takes that for its value.
      *) [ -z "$sub" ] && [ "$group" != api ] || OPT_NEXT="" ;;
    esac
    [ -z "$OPT_NEXT" ] || i=$((i + 1))
  done
  GH_INPUT=$INPUT

  case "$group $sub" in
    ' ') return 0 ;;
    'alias '* | 'attestation '* | 'auth '* | 'browse '* | 'cache '* | 'co '* | 'codespace '* | 'completion '* | \
      'config '* | 'copilot '* | 'extension '* | 'gpg-key '* | 'help '* | 'licenses '* | 'org '* | 'preview '* | \
      'ruleset '* | 'run '* | 'search '* | 'secret '* | 'ssh-key '* | 'status '* | 'variable '* | \
      'version '*) return 0 ;;
    'gist delete' | 'issue delete' | 'label delete' | 'release delete' | 'release delete-asset') return 0 ;;
    'repo archive' | 'repo autolink' | 'repo delete' | 'repo deploy-key' | 'repo fork' | 'repo gitignore' | \
      'repo license' | 'repo unarchive') return 0 ;;
    'project close' | 'project delete' | 'project field-delete' | 'project item-add' | 'project item-archive' | \
      'project item-delete' | 'project link' | 'project mark-template' | 'project unlink') return 0 ;;
    'project item-edit') [[ $1 =~ \ --(body|text|title) ]] || return 0 ;;
    'api '* | *' ') ;;
    *)
      # In any group. One that names gh again is more than it seems.
      case $sub in
        checks | checkout | clone | diff | disable | download | enable | field-list | item-list | list | \
          set-default | status | sync | verify | verify-asset | view) [[ " $1 " == *' gh '* ]] || return 0 ;;
      esac
      ;;
  esac
  case $group in pr | issue | release | gist | label | project | repo | workflow) [ -n "$sub" ] || return 0 ;; esac

  case $group in
    api)
      w=${args[0]-}
      if [ "$w" = graphql ]; then
        # It names no repo, so the checkout's is taken for it.
        graphql_writes "$fields" "$unread" "$2" "$1" || return 0
        GH_WRITES=1 GH_DEFAULT=1
        return 0
      elif [ "$method" != writes ]; then
        [ -n "$sent" ] && [ -z "$method" ] || return 0
      fi
      gh_api_target_to "$w"
      GH_TARGETS=$REPLY
      ;;
    gist)
      GH_TARGETS='? ?'
      case $sub in
        create | new) i=0; [ "${#args[@]}" -gt 0 ] || GH_FILES+=-$'\n' ;;
        # Its first word is the gist.
        edit) i=1 ;;
        *) i=${#args[@]} ;;
      esac
      for ((; i < ${#args[@]}; i++)); do GH_FILES+=${args[i]}$'\n'; done
      ;;
    repo)
      case $sub in
        create | new)
          [ -z "$hidden" ] || return 0
          GH_TARGETS='? ?'
          [ -z "$push" ] || GH_PUSHES=$source
          ;;
        *)
          for ((i = 0; i < ${#args[@]}; i++)); do
            case ${args[i]} in */*) gh_repo_to "${args[i]}"; GH_TARGETS+=$REPLY$'\n' ;; esac
          done
          ;;
      esac
      ;;
    pr | issue)
      # A URL to one is in the repo it names. Text may be one too, so it adds a repo to
      # judge and takes none away.
      [ -n "$GH_TARGETS" ] || GH_DEFAULT=1
      for ((i = 0; i < ${#args[@]}; i++)); do
        case $sub:${args[i]} in
          *:http*://* | transfer:*/*) gh_repo_to "${args[i]}"; GH_TARGETS+=$REPLY$'\n' ;;
        esac
      done
      ;;
  esac
  GH_WRITES=1
  [ -n "$GH_TARGETS" ] || GH_DEFAULT=1
}

# checkout_repos_to <dir>: REPLY is "owner repo" of the repo gh writes to from there,
# a line each: the one gh repo set-default chose, else each of the remotes gh
# looks at first, else every remote. Empty when none is on GitHub.
checkout_repos_to() {
  local name url kind remotes first="" all=""
  REPLY=""
  remotes=$(git -C "$1" config --get-regexp '^remote\..*\.gh-resolved$' 2>/dev/null)
  if [ -n "$remotes" ]; then
    name=${remotes%%$'\n'*}
    url=${name##* }
    if [ "$url" != base ]; then gh_repo_to "$url"; return; fi
    name=${name#remote.} name=${name%.gh-resolved *}
    owner_repo_to "$(git -C "$1" remote get-url "$name" 2>/dev/null)"
    return
  fi
  remotes=$(git -C "$1" remote -v 2>/dev/null)
  while read -r name url kind; do
    case $kind in '(fetch)'*) ;; *) continue ;; esac
    owner_repo_to "$url"
    [ -n "$REPLY" ] || continue
    all+=$REPLY$'\n'
    case $name in upstream | github | origin) first+=$REPLY$'\n' ;; esac
  done <<<"$remotes"
  REPLY=${first:-$all}
}

# gh_default_targets_to <command> <dir> <cwd>: REPLY is "owner repo" of each repo gh
# may write to when its words name none, a line each: what the command sets GH_REPO
# to, that of the directory it runs in and that of the session's. "? ?", which counts
# as public, for a GH_REPO, a directory (GH_LOST) or a repo that is not known; the
# session's own directory, when gh runs elsewhere, adds nothing then.
gh_default_targets_to() {
  local w targets=""
  local -a words=()
  read -ra words <<<"$1"
  for w in ${words[@]+"${words[@]}"}; do
    # shellcheck disable=SC2016 # PowerShell's spelling of it
    case ${w#'$env:'} in
      GH_REPO=?*) gh_repo_to "${w#*GH_REPO=}"; targets+=$REPLY$'\n' ;;
      GH_REPO | GH_REPO=) targets+='? ?'$'\n' ;;
    esac
  done
  if [ -z "$GH_LOST" ]; then checkout_repos_to "$2"; else REPLY=""; fi
  targets+=${REPLY:-? ?}$'\n'
  if [ "$2" != "$3" ]; then checkout_repos_to "$3"; targets+=$REPLY; fi
  REPLY=$targets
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
    privacy_in_time || return 1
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
    (cd "$proot" && commits_text "${refs[@]}" ${not[@]+"${not[@]}"}) |
      head -c "$PRIVACY_MAX_BYTES" || true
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

# named_files <path>: section_file for it, or for each file it matches as a pattern.
named_files() {
  local f IFS="" found=1
  ! section_file "$1" || return 0
  case $1 in *[*?[]*) ;; *) return 1 ;; esac
  # shellcheck disable=SC2086 # expanded, and with no IFS not split
  for f in $1; do
    section_file "$f" || return 1
    found=0
  done
  return "$found"
}

# not_reviewed <what>: refuse a call whose text cannot be read here, and say why.
not_reviewed() {
  echo "Not reviewed: $1 Write it to a file in an earlier command, and name that file." >&2
  return 1
}

# place_to <name> <dir> <known>: REPLY is the path of a file a command run in that
# directory names; empty where the shell picks it. Where the directory is not known, it
# is looked for in the session's.
place_to() {
  # shellcheck disable=SC2016 # the shell's own name for that directory
  case $1 in
    '$PWD' | '$PWD/'*) resolve_to ".${1#?PWD}" ;;
    '${PWD}' | '${PWD}/'*) resolve_to ".${1#*\}}" ;;
    *) resolve_to "$1" ;;
  esac
  case $REPLY in
    '' | /* | [A-Za-z]:[/\\]*) ;;
    *) if [ -n "$3" ]; then REPLY=$2/$REPLY; else REPLY=${cwd:-.}/$REPLY; fi ;;
  esac
}

# published_file <name> <dir> <known> <call>: the text of a file that call publishes,
# - for its stdin. 1, and says so, for one that cannot be read: its text would go out
# unreviewed. Nothing for a process substitution (\x1e), or a file the command writes
# itself, whose text is in the command where the command holds it.
published_file() {
  local raw=$1
  case $raw in
    - | /dev/stdin | /dev/fd/0)
      [ -n "$INPUT" ] || { fed_text "$4" "$2" "$3"; return; }
      raw=$INPUT
      ;;
  esac
  case $raw in '' | /dev/null | $'\x1e') return 0 ;; esac
  place_to "$raw" "$2" "$3"
  [ -z "$REPLY" ] || ! named_files "$REPLY" || return 0
  cmd_writes "$raw" || not_reviewed "${raw//$'\x1f'/ }, which this command publishes, could not be read."
}

# fed_text <call> <dir> <known>: the text each pipe into that call in cmd carries; 1,
# and says so, where a command in it makes text that is not in the command or a file.
fed_text() {
  # feed: the commands whose output goes into the next one, a line each; outer and
  # made: for each open group, what is piped into it and what it has put out so far.
  local left=$cmd before="" feed seg w i depth closed
  local -a words=() outer=() made=()
  while [[ $left == *"$1"* ]]; do
    before+=${left%%"$1"*} left=${left#*"$1"} feed="" seg="" depth=0 closed=""
    read -ra words <<<"$before"
    for ((i = 0; i < ${#words[@]}; i++)); do
      w=${words[i]}
      case $w in
        '|' | '|&' | '(' | '{' | ')' | '}' | ';' | '&' | '&&' | '||' | ';;' | ';&' | ';;&') ;;
        *) seg+=" $w"; continue ;;
      esac
      [ -z "$seg" ] || feed+=$seg$'\n'
      seg=""
      case $w in
        '|' | '|&') ;;
        '(' | '{') outer[depth]=$feed depth=$((depth + 1)) made[depth]="" feed="" ;;
        ')' | '}')
          if [ "$depth" -gt 0 ]; then
            feed=${made[depth]}$feed depth=$((depth - 1))
            [ "$w" != ')' ] || closed=1
            continue
          fi
          ;;
        *)
          # A ( ) before a ; may be a substitution in the next command: what of it can
          # be read is, and the rest is as open as a variable is there.
          if [ -n "$closed" ] && [ "$w" = ';' ] && [ -n "$feed" ]; then
            feed="?${feed%$'\n'}" feed=${feed//$'\n'/$'\n?'}$'\n'
          fi
          [ "$depth" -eq 0 ] || made[depth]+=$feed
          feed=""
          ;;
      esac
      closed=""
    done
    # A group reads what is piped into it.
    while [ -z "$feed" ] && [ "$depth" -gt 0 ]; do depth=$((depth - 1)) feed=${outer[depth]}; done
    [ -n "$feed" ] || { not_reviewed "the text this command reads from stdin could not be read."; return; }
    while IFS= read -r seg; do
      case $seg in
        '?'*) source_text "${seg#\?}" "$2" "$3" 2>/dev/null || true ;;
        *) source_text "$seg" "$2" "$3" || return 1 ;;
      esac
    done <<<"${feed%$'\n'}"
    before+=$1
  done
}

# source_text <command> <dir> <known>: the files a command in a pipe reads, when it is
# one that passes on its own words and those files; else 1, and says so.
source_text() {
  local INPUT="" OPT_NEXT w i=0 name program="" file
  local -a words=()
  read -ra words <<<"$1"
  # PowerShell pipes a string as it stands: the command holds it.
  [ "$tool" != PowerShell ] || [ "${#words[@]}" -ne 1 ] || return 0
  while [[ ${words[i]-} == [A-Za-z_]*=* ]]; do i=$((i + 1)); done
  name=${words[i]-}
  case $name in
    echo | printf) return 0 ;;
    cat | Get-Content) name='cat' ;;
    # Their first word is a program, not a file.
    jq | sed) program=1 ;;
    head | tail | tr) ;;
    *) name="" ;;
  esac
  for ((i++; i < ${#words[@]}; i++)); do
    w=${words[i]} file=""
    if input_to "$w"; then
      [ -z "$OPT_NEXT" ] || i=$((i + 1))
      continue
    fi
    # Text the command holds needs no reading, a variable in it neither, as for echo.
    case $name:$w in
      tr:*) continue ;;
      jq:--args | jq:--jsonargs) break ;;
      jq:--arg | jq:--argjson) i=$((i + 2)); continue ;;
      jq:--rawfile | jq:--slurpfile) i=$((i + 2)) file=1 ;;
      jq:-f | jq:--from-file | sed:-f) i=$((i + 1)) file=1 program="" ;;
      sed:-e) i=$((i + 1)) program=""; continue ;;
      jq:--indent | head:-[nc] | tail:-[nc]) i=$((i + 1)); continue ;;
      *:-*) continue ;;
    esac
    if [ -n "$file" ]; then w=${words[i]-}; elif [ -n "$program" ]; then program=""; continue; fi
    place_to "$w" "$2" "$3"
    if [ -n "$REPLY" ] && named_files "$REPLY"; then continue; fi
    cmd_writes "$w" || name=""
  done
  [ -n "$name" ] || { not_reviewed "what is piped into this command could not be read."; return; }
  [ -z "$INPUT" ] || published_file - "$2" "$3" ""
}

# commit_files_to <words after commit>: REPLY is each file git commit takes its
# message from, a line each; INPUT is what its stdin is read from.
commit_files_to() {
  local i files="" OPT VAL OPT_NEXT
  local -a words=()
  read -ra words <<<"$1"
  for ((i = 0; i < ${#words[@]}; i++)); do
    if ! input_to "${words[i]}"; then
      case ${words[i]} in --) break ;; -?*) ;; *) continue ;; esac
      option_to "${words[i]}" "${words[i + 1]-}" aeinopqsvz
      case $OPT in
        # Any start of --file that git takes for it.
        -F | --fil*) files+=$VAL$'\n' ;;
        -m | --m*) ;;
        -?) case $VAL in -?*) OPT_NEXT="" ;; esac ;;
        *) OPT_NEXT="" ;;
      esac
    fi
    [ -z "$OPT_NEXT" ] || i=$((i + 1))
  done
  REPLY=$files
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
# writes to a public repo, a line each as gh_calls_to has it, and pushes gains the
# repo that one pushes itself.
gh_public_writes_to() {
  local line d rest targets owner repo push_root
  gh_calls_to "$1" "$2"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    privacy_in_time || exit 1
    IFS=$'\t' read -r d rest <<<"$line"
    gh_call_to "$rest" "$d"
    [ -n "$GH_WRITES" ] || continue
    targets=$GH_TARGETS
    if [ -n "$GH_DEFAULT" ]; then
      gh_default_targets_to "$1" "$d" "$2"
      targets+=$'\n'$REPLY
    fi
    if [ -n "$GH_OPENS" ]; then
      while read -r owner repo; do
        [ -z "$repo" ] || forget_visibility "$owner" "$repo"
      done <<<"$targets"
    else
      any_public "$targets" || continue
    fi
    gh_public+=$line$'\n'
    [ -n "$GH_PUSHES" ] || continue
    # In a directory that is not known, only a full path says which commits.
    if [ -z "$GH_LOST" ]; then
      place_to "$GH_PUSHES" "$d" 1
    else
      resolve_to "$GH_PUSHES"
      case $REPLY in /* | [A-Za-z]:[/\\]*) ;; *) REPLY="" ;; esac
    fi
    if [ -z "$REPLY" ] || ! push_root=$(git -C "$REPLY" rev-parse --show-toplevel 2>/dev/null); then
      echo "Not reviewed: the commits gh repo create would push could not be read. Make them in an earlier" >&2
      echo "command, then create the repo in a command of its own, run from its directory." >&2
      exit 1
    fi
    pushes+="git"$'\x1c'"$push_root"$'\x1c\x1c\x1c'"$push_root"$'\n'
  done <<<"$GH_CALLS"
}

# same_repo <checkout> <checkout>: they are one repo, or worktrees of one.
same_repo() {
  [ "$1" != "$2" ] || return 0
  [ "$(repo_common_dir "$1")" = "$(repo_common_dir "$2")" ]
}
repo_common_dir() {
  cd "$1" && cd "$(git rev-parse --git-common-dir)" && pwd -P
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

# repo_root_to <dir>: in collect, REPLY is the repo that directory is in, "?"
# for none when where the git runs is not known (GIT_SUBS_LOST), else empty. A
# directory the command has yet to make is judged by the session's.
repo_root_to() {
  local d=$1
  [ -d "$d" ] || d=${cwd:-.}
  REPLY=$(git -C "$d" rev-parse --show-toplevel 2>/dev/null) || REPLY=${GIT_SUBS_LOST:+?}
}

# publish_text: in collect, the command and what its commits, pushes and gh
# writes send, but for the tags' messages.
publish_text() {
  local INPUT d rest f files root base known=1
  [ -z "$GH_LOST" ] || known=""
  section_head "command"
  printf '%s\n' "$ran"
  # The files a gh call or a commit reads its text from. Before what git publishes,
  # whose size could push it past what the reviewer reads.
  while IFS=$'\t' read -r d rest; do
    [ -n "$d" ] || continue
    gh_call_to "$rest" "$d"
    INPUT=$GH_INPUT files=$GH_FILES
    while IFS= read -r f; do
      privacy_in_time && published_file "$f" "$d" "$known" "gh $rest" || return 1
    done <<<"$files"
  done <<<"$gh_public"
  if [ -n "$commits" ]; then
    git_subs_to "$cmd" "${cwd:-.}" commit
    while IFS=$'\t' read -r _ d rest; do
      repo_root_to "$d"
      [[ -n $REPLY && $'\n'$commits == *$'\n'"$REPLY"$'\n'* ]] || continue
      INPUT=""
      commit_files_to "$rest"
      files=$REPLY
      while IFS= read -r f; do
        published_file "$f" "$d" 1 "commit $rest" || return 1
      done <<<"$files"
    done <<<"$GIT_SUBS"
  fi
  while IFS= read -r root; do
    case $root in '' | '?') continue ;; esac
    # Against HEAD, not only the index: `git add x && git commit` arrives as
    # one command, before x is staged.
    section_head "change to commit"
    # A repo with no commit yet has no HEAD: the empty tree stands in, or the
    # staged files would be in neither section.
    base=HEAD
    git -C "$root" rev-parse --verify -q HEAD >/dev/null || base=$(git -C "$root" hash-object -t tree /dev/null)
    git -C "$root" diff --no-color --no-ext-diff "$base" 2>/dev/null | grep '^[+@]' | head -c "$PRIVACY_MAX_BYTES"
    section_head "untracked files"
    (cd "$root" && git ls-files -z --others --exclude-standard | xargs -0 -r head -c 20000 2>/dev/null) |
      head -c "$PRIVACY_MAX_BYTES"
  done <<<"$commits"
  # Beside a commit too: a push carries what is already committed.
  pushed_text "$pushes"
}

# collect: print the text this call would publish; exit 0 when it publishes
# nothing to a public repo.
collect() {
  local payload=$1 tool ran cmd cwd root owner repo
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
  # commits: each repo the command commits in, a line each, ? for one not known. Where
  # a commit or a push runs is judged by the last directory that could be read.
  local commits="" pushes="" pkind pdir
  git_subs_to "$cmd" "${cwd:-.}" commit
  while IFS=$'\t' read -r _ pdir _; do
    [ -n "$pdir" ] || continue
    repo_root_to "$pdir"
    [[ -z $REPLY || $'\n'$commits == *$'\n'"$REPLY"$'\n'* ]] || commits+=$REPLY$'\n'
  done <<<"$GIT_SUBS"

  # pushes: a line for each push in the command, which may leave from
  # different repos to different remotes: git or ? (git_subs_to), its repo, its
  # remote, its words after push and its directory, apart by \x1c. The repo
  # is empty where it runs in none; the remote is empty where git_subs_to is
  # unsure of the push, the shell picks it at run time, or the command sets
  # git's config or repo in its environment. Those are judged, and not left
  # to git's hook. A push in no repo is ? when it may be in one: after a move that
  # could not be read, or in one the command makes.
  local prest proot r overridden=""
  [[ $cmd =~ GIT_(CONFIG|DIR) ]] && overridden=1
  git_subs_to "$cmd" "${cwd:-.}" push
  [ -z "$GIT_SUBS" ] || while IFS=$'\t' read -r pkind pdir prest; do
    repo_root_to "$pdir"
    proot=${REPLY#\?}
    if [ "$REPLY" = '?' ] || [[ -z $proot && $cmd == *' init '* ]]; then pkind='?'; fi
    [ -n "$proot" ] || [ "$pkind" = '?' ] || continue
    r=""
    [ -n "$overridden" ] || [ "$pkind" = '?' ] || { git_push_remote_to "$prest" "$proot"; r=$REPLY; }
    pushes+="$pkind"$'\x1c'"$proot"$'\x1c'"$r"$'\x1c'"$prest"$'\x1c'"$pdir"$'\n'
  done <<<"${GIT_SUBS%"$SHELL_CMD_NL"}"

  # Left to git when every commit and push in the command reaches git's hook
  # for it untouched, in the repo it runs in; otherwise judged here, from the
  # text. Options are read with their quotes taken off, not dropped:
  # '--no-verify' still skips hooks. .gitconfig runs the hook from ~/bin, and
  # does nothing where that is missing.
  if [ -n "$commits$pushes" ] && [ -x "$HOME/bin/git_hook_claude_privacy.sh" ] && ! git_hooks_tampered "$cmd"; then
    local judge_here=""
    if [ -n "$commits" ]; then
      git_skips_hooks "$cmd" commit && judge_here=1
      while IFS= read -r root; do
        [ -z "$root" ] || git_config_hook_runs "$root" git_hook_claude_privacy.sh commit-msg enabled || judge_here=1
      done <<<"$commits"
    fi
    if [ -n "$pushes" ]; then
      git_skips_hooks "$cmd" push && judge_here=1
      while IFS=$'\x1c' read -r pkind proot r prest pdir; do
        [ -n "$pkind" ] || continue
        [ -n "$proot" ] && [ -n "$r" ] && git_config_hook_runs "$proot" git_hook_claude_privacy.sh pre-push enabled ||
          judge_here=1
      done <<<"$pushes"
    fi
    [ -n "$judge_here" ] || commits="" pushes=""
  fi
  # What is left is judged here, each part by its own destination: only one bound
  # for a public repo is read. The command is one text, and is read whole.
  local all_pushes=$pushes gh_public="" GH_LOST=""
  pushes=""
  while IFS=$'\x1c' read -r pkind proot r prest pdir; do
    [ -n "$pkind" ] || continue
    push_targets_to "$proot" "$r" "$pdir"
    ! any_public "$REPLY" ||
      pushes+="$pkind"$'\x1c'"$proot"$'\x1c'"$r"$'\x1c'"$prest"$'\x1c'"$pdir"$'\n'
  done <<<"$all_pushes"
  if [[ $cmd == *gh* ]]; then
    # shellcheck disable=SC2016 # as typed
    local top='$(git rev-parse --show-toplevel)' quiet='$(git rev-parse --show-toplevel 2>/dev/null)' placed
    placed=${ran//"$top"/$GH_TOP}
    placed=${placed//"$quiet"/$GH_TOP}
    [ "$placed" = "$ran" ] || { shell_cmd_read_to "$tool" "$placed"; cmd=$REPLY; }
    gh_public_writes_to "$cmd" "${cwd:-.}"
  fi
  # A commit goes to its repo's origin, and where a push beside it sends it; one git_subs_to
  # cannot place may leave from any repo.
  local all_commits=$commits public
  commits=""
  while IFS= read -r root; do
    [ -n "$root" ] || continue
    [ "$root" != '?' ] && public="" || public=1
    while IFS=$'\x1c' read -r pkind proot _; do
      [ -n "$pkind" ] && [ -z "$public" ] || continue
      [ "$pkind" != '?' ] && ! same_repo "$proot" "$root" || public=1
    done <<<"$pushes"
    [ -n "$public" ] || ! any_public "$(owner_repo "$(git -C "$root" remote get-url origin 2>/dev/null)")" || public=1
    [ -z "$public" ] || commits+=$root$'\n'
  done <<<"$all_commits"
  [ -n "$commits$pushes$gh_public" ] || exit 0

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
# Claude Code drops a hook at 60 s and lets the call go, so this refuses before
# that, with room for the kill of a review that ignores its end.
PRIVACY_DEADLINE=55
shell_cmd_squeeze "$payload"
shopt -s nocasematch
case "$REPLY" in *git*commit* | *git*push* | *gh\ * | *gh\\t* | *gh.exe* | *mcp__*github*) ;; *) exit 0 ;; esac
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
