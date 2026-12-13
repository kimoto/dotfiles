#!/bin/bash
# shell_cmd_plain <tool> <command>: a shell tool's command rewritten so the
# hooks' bash-shaped patterns read it as git and gh would run. This file is
# *sourced*, not executed, by the review gate, the secret scan, the privacy
# check and the PR reminder, so all four see the same command.
#
# Either shell: git.exe and gh.exe, or a path to them, are git and gh.
# PowerShell only: names ignore case, a backtick escapes the next character
# (g`it is git; one before a line break continues the line), the call
# operator runs a quoted name or path (& "git"), and Set-Location, sl,
# Push-Location and pushd at the start of a command move as cd does.
# Bracket classes, not sed's I flag: BSD sed has no I.
# Not read: a command run through another one (cmd /c, Start-Process, iex).
# The hooks are help for an agent's own judgement, not a wall.
# A hook's quick exit tests the payload without backticks and under
# nocasematch, so it does not skip a spelling this function reads.
shell_cmd_plain() {
  local c=${2//$'\r'/}
  local git='[Gg][Ii][Tt]' gh='[Gg][Hh]' exe='\.[Ee][Xx][Ee]'
  if [ "$1" = PowerShell ]; then
    local nl='
'
    # The gate reads a line break as "; ".
    c=${c//\`$nl/ } c=${c//\`; / } c=${c//\`/}
    local loc='[Ll][Oo][Cc][Aa][Tt][Ii][Oo][Nn]' push='[Pp][Uu][Ss][Hh]'
    local cd_words="[Ss][Ee][Tt]-$loc|[Ss][Ll]|$push-$loc|${push}[Dd]|[Cc][Dd]|[Cc][Hh][Dd][Ii][Rr]"
    # Two expressions, not one with a backreference to the quote: POSIX ERE
    # has none in a pattern.
    c=$(sed -E \
      -e "s/&[[:space:]]*\"([^\"]*[\\\\/])?($git|$gh)($exe)?\"/\\& \\2/g" \
      -e "s/&[[:space:]]*'([^']*[\\\\/])?($git|$gh)($exe)?'/\\& \\2/g" \
      -e "s/(^|[;&|({])([[:space:]]*)($cd_words)[[:space:]]+(-[A-Za-z]+(:|[[:space:]]+))?/\\1\\2cd /g" \
      -e "s/(^|[;&|({[:space:]])$git([[:space:]]|\$)/\\1git\\2/g" \
      -e "s/(^|[;&|({[:space:]])$gh([[:space:]]|\$)/\\1gh\\2/g" \
      <<<"$c")
  fi
  sed -E \
    -e "s/(^|[;&|({[:space:]])([^[:space:];&|(){}\"']*[\\\\/])?($git)$exe([[:space:]]|\$)/\\1git\\4/g" \
    -e "s/(^|[;&|({[:space:]])([^[:space:];&|(){}\"']*[\\\\/])?($gh)$exe([[:space:]]|\$)/\\1gh\\4/g" \
    <<<"$c"
}


# shell_cmd_drop_heredocs: stdin with the body of each here-document removed,
# so a script or file a command feeds to another program is not read as
# commands. The line that opens one stays, with whatever follows it. A body
# that never closes is kept: what opened it may have been text (a quote over
# several lines), and hiding the rest would hide a push. Not read: a body run
# as a script (bash <<EOF); the hooks stop forgetting, not evasion.
shell_cmd_drop_heredocs() {
  awk -v q="'" '
    function shift_delim(  i) {
      for (i = 1; i < n; i++) { delim[i] = delim[i + 1]; tabs[i] = tabs[i + 1] }
      n--
    }
    n > 0 {
      body = body $0 "\n"
      line = $0
      if (tabs[1]) sub(/^\t+/, "", line)
      if (line == delim[1]) { shift_delim(); body = "" }
      next
    }
    {
      print
      s = $0
      # A here-string is not a here-document, and nor is a shift: past ((
      # or let, nothing on the line is read for one.
      gsub(/<<</, "", s)
      # An escaped < is a literal one; an escaped backslash is not an escape.
      gsub(/\\\\/, "", s)
      gsub(/\\</, "", s)
      sub(/\(\(.*/, "", s)
      sub(/(^|[;&|( \t])let[ \t].*/, "", s)
      # <<'\''EOF'\'' and <<"EOF" read as <<EOF, before quoted text is dropped.
      word = "[A-Za-z_][^ \t;&|<>()" q "\"]*"
      while (match(s, "<<-?[ \t]*[" q "\"]" word "[" q "\"]")) {
        seg = substr(s, RSTART, RLENGTH)
        gsub("[" q "\"]", "", seg)
        s = substr(s, 1, RSTART - 1) seg substr(s, RSTART + RLENGTH)
      }
      gsub(q "[^" q "]*" q, "", s)
      gsub("\"[^\"]*\"", "", s)
      # A comment is text: its << opens nothing.
      sub(/(^|[ \t;&|(])#.*/, "", s)
      while (match(s, "<<-?[ \t]*" word)) {
        tok = substr(s, RSTART, RLENGTH)
        s = substr(s, RSTART + RLENGTH)
        n++
        tabs[n] = (substr(tok, 3, 1) == "-")
        sub(/^<<-?[ \t]*/, "", tok)
        delim[n] = tok
      }
    }
    END { printf "%s", body }
  '
}

# git_skips_hooks <bare> <commit|push>: the command's git commit (or push)
# passes --no-verify, any prefix of it git accepts, or commit's -n, so no git
# hook will see it and the Claude Code hook has to look instead.
git_skips_hooks() {
  local opts='(^|[[:space:]])(--no-v[a-z]*)([[:space:]=]|$)'
  [ "$2" = commit ] && opts='(^|[[:space:]])(--no-v[a-z]*|-[A-Za-z]*n[A-Za-z]*)([[:space:]=]|$)'
  grep -qE "$opts" <<<"$(grep -oE "$2([[:space:]]+[^;&|]*)?" <<<"$1")"
}

# git_hooks_tampered <bare>: the command may change, for itself, which hooks
# git runs or what they see — an assignment before a command, env, export or
# unset, or git's -c / --config-env — so a git hook is not to be counted on.
git_hooks_tampered() {
  local assigns='(^|[;&|(]|&&|\|\|)[[:space:]]*[A-Za-z_][A-Za-z0-9_]*='
  grep -qE "$assigns|(^|[^A-Za-z0-9_./-])(env|export|unset)([[:space:]]|\$)" <<<"$1" && return 0
  grep -qE '(^|[^A-Za-z0-9_./-])git([[:space:]]+[^;&|[:space:]]+)*[[:space:]]+(-c|--config-env)([[:space:]=]|$)' <<<"$1"
}

# git_config_hook_runs <dir> <script> <event> [enabled]: Git 2.54+ runs
# config-based hooks, and one in <dir>'s config names <script> for <event>, so
# git itself handles it. With `enabled`, a hook turned off does not count; the
# secret scan leaves that out, since a repo that turned its scan off decided.
git_config_hook_runs() {
  local v maj min name
  v=$(git --version 2>/dev/null | sed -nE 's/^git version ([0-9]+)\.([0-9]+).*/\1 \2/p')
  read -r maj min <<<"$v"
  [ -n "${maj:-}" ] && { [ "$maj" -gt 2 ] || { [ "$maj" -eq 2 ] && [ "$min" -ge 54 ]; }; } || return 1
  while read -r name _; do
    name=${name#hook.}
    name=${name%.command}
    git -C "$1" config --get-all "hook.$name.event" 2>/dev/null | grep -qxF "$3" || continue
    [ "${4:-}" = enabled ] && [ "$(git -C "$1" config --type=bool "hook.$name.enabled" 2>/dev/null)" = false ] &&
      continue
    return 0
  done < <(git -C "$1" config --get-regexp '^hook\..*\.command$' 2>/dev/null | grep -F "$2")
  return 1
}


# unquote: stdin with a quote taken off each end.
unquote() { sed -E "s/^['\"]//; s/['\"]\$//"; }

# resolve <p>: a path as the shell would read it, as far as a hook can: ~ and $HOME expand,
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

# walk <dir> <p>: dir after a cd or git -C to p: an absolute p replaces it, a relative one is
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

# shell_mask_quoted: stdin with the blanks and ; & | inside each quoted
# string swapped for control bytes, quotes kept: a quoted path stays one word,
# and a commit message that names git commit or cd no longer reads as one.
# shell_unmask turns them back.
shell_mask_quoted() {
  awk '{
    out = ""; q = ""
    for (i = 1; i <= length($0); i++) {
      c = substr($0, i, 1)
      if (q == "") { if (c == "\047" || c == "\"") q = c }
      else if (c == q) q = ""
      else if (c == " ") c = "\001"
      else if (c == "\t") c = "\002"
      else if (c == ";") c = "\003"
      else if (c == "&") c = "\004"
      else if (c == "|") c = "\005"
      out = out c
    }
    print out
  }'
}
shell_unmask() { tr '\001\002\003\004\005' ' \t;&|'; }

# git_sub_dir <command> <cwd> <sub>: the directory the command's last git <sub>
# (a regex: commit, push) runs in: the last cd before it, then its own -C, each
# taken from the one before. The cwd when it names neither.
git_sub_dir() {
  local cmd dir=$2 before cd_dir c_dir word="[^[:space:];&|]+"
  local re="^(.*)git([[:space:]][^;&|]*)?[[:space:]]($3)([[:space:];&|)]|\$)"
  cmd=$(shell_mask_quoted <<<"$1")
  cmd=${cmd//$'\n'/; }
  if [[ $cmd =~ $re ]]; then
    before=${BASH_REMATCH[1]}
    cd_dir=$(printf '%s' "$before" | grep -oE "(^|[;&|])[[:space:]]*cd[[:space:]]+$word" | tail -n 1 |
      sed -E 's/^[;&|]?[[:space:]]*cd[[:space:]]+//' | unquote | shell_unmask)
    dir=$(walk "$dir" "$cd_dir")
    c_dir=$(printf '%s' "${BASH_REMATCH[0]#"$before"}" | grep -oE "git[[:space:]]+-C[[:space:]]+$word" |
      head -n 1 | sed -E 's/^git[[:space:]]+-C[[:space:]]+//' | unquote | shell_unmask)
    dir=$(walk "$dir" "$c_dir")
  fi
  printf '%s\n' "${dir:-.}"
}
