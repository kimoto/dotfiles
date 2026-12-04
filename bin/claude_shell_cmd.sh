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
