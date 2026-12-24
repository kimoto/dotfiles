#!/bin/bash
# The command a shell tool is about to run, read once the way the shell reads
# it, so the hooks' bash-shaped patterns see the words git and gh will get.
# This file is *sourced*, not executed, by the review gate, the secret scan,
# the privacy check and the PR reminder, so all four see the same command.
#
# shell_cmd_read_to <tool> <command> sets REPLY to it, on one line:
# - commands are joined by " ; ", and each word is printed with its quotes,
#   escapes and line continuations resolved: git 'pu'sh is git push;
# - a blank, a line break or a ;&|()<> that quoting made part of a word is
#   \x1f (a blank) or \x1e (the rest), so "a b" stays one word and a quoted
#   git push is not a push; a $ or ` that quoting made text is \x1e too, so a
#   $ left in the output is always an expansion the hook cannot know; an empty
#   word ("") is \x1e, so the words after it keep their places;
# - a comment and a here-document body are gone; a command substitution,
#   process substitution or backquote is \x1e in its word, and its commands
#   run first, in a subshell: ( cmd ) ; before the line that holds it;
# - after if, then, do, else, elif, while, until, ! and {, a " ; " is added,
#   so the next word starts a command as a pattern expects.
#
# ★One scanner keeps its state across lines: a quote, a here-document or a
#  continued line changes how the next line reads, which a pattern applied
#  line by line cannot know.
# Bash and PowerShell are read apart: PowerShell escapes with a backtick, has
# no here-document and treats \ as a plain character. Either shell: git.exe
# and gh.exe, or a path to them, are git and gh. PowerShell only: names ignore
# case, the call operator runs a quoted name or path (& "git"), and
# Set-Location, sl, Push-Location and pushd at the start of a command move as
# cd does.
# Not read: a command run through another one (bash -c, cmd /c, eval, iex,
# Start-Process), a here-document fed to a shell, a PowerShell here-string's
# subexpressions or --%, a case pattern inside $(...), or the escapes in
# $'...' (\x70 stays x70). The hooks are help for an
# agent's own judgement, not a wall.
# A hook's quick exit tests shell_cmd_squeeze of the payload under
# nocasematch, so it does not skip a spelling this file reads.
# The two bytes shell_cmd_read_to writes for text inside a word. A pattern that
# looks for the start of a word leaves them out of its boundary class, so a
# word quoted inside another is not one: [^A-Za-z0-9_$SHELL_CMD_TEXT-].
SHELL_CMD_TEXT=$'\x1f\x1e'

# git's own options in shell_cmd_read_to output, up to its subcommand: -C dir,
# -c x=y, --no-pager, and a redirection, which may sit anywhere in a command.
# shellcheck disable=SC2034 # read by the hooks that source this file
SHELL_CMD_GIT_OPTS='([[:space:]]+(-[^[:space:]]+([[:space:]]+[^[:space:]-][^[:space:]]*)?'
SHELL_CMD_GIT_OPTS+='|([0-9*]*[<>]|&>)[^[:space:]]*))*'

# Each fork of a process is a few ms on every shell call, so the steps below
# keep their results in REPLY (or a named global) rather than print them for a
# $(...) to read.
SHELL_CMD_NL=$'\n'
# Results kept for the rest of a run, never taken from the environment.
unset SHELL_CMD_GIT_VERSION

# shell_cmd_read_to <tool> <command>: REPLY is the command as read above.
# A Bash command with no .exe in it skips the sed, which would leave it as it is.
shell_cmd_read_to() {
  local c
  if [ "$1" = PowerShell ]; then
    c=$(shell_cmd_scan "$1" <<<"$2")
  else
    c=$(awk -v ps=0 -v Q="'" "$SHELL_CMD_AWK" <<<"$2")
    case $c in
      *.[Ee][Xx][Ee]*) ;;
      *) REPLY=$c && return ;;
    esac
  fi
  REPLY=$(shell_cmd_plain "$1" "$c")
}

# shell_cmd_ascii <text>: every byte of it is ASCII. Where that holds, and
# the text is one line, a bash [[ =~ ]] reads it as grep -E does; grep marks
# a line with a byte that is not valid in the locale as binary.
shell_cmd_ascii() {
  local LC_ALL=C
  case $1 in *[$'\x80'-$'\xff']*) return 1 ;; esac
}

# shell_cmd_grep_q <ERE> <text>: grep -qE <ERE> <<<text, in bash where it
# reads the same.
shell_cmd_grep_q() {
  if [[ $2 != *"$SHELL_CMD_NL"* ]] && shell_cmd_ascii "$2"; then
    [[ $2 =~ $1 ]]
  else
    grep -qE "$1" <<<"$2"
  fi
}

# shell_cmd_printf_grep_q <ERE> <text>: printf '%s' text | grep -qE <ERE>,
# under pipefail, in bash where it reads the same: text short enough that
# printf has written it all before grep can stop reading.
shell_cmd_printf_grep_q() {
  if [ "${#2}" -lt 4096 ] && [[ $2 != *"$SHELL_CMD_NL"* ]] && shell_cmd_ascii "$2"; then
    [[ $2 =~ $1 ]]
  else
    printf '%s' "$2" | grep -qE "$1"
  fi
}

# shell_cmd_chomp: REPLY without its trailing line breaks, as $(...) leaves a
# value.
shell_cmd_chomp() {
  while [[ $REPLY == *"$SHELL_CMD_NL" ]]; do REPLY=${REPLY%"$SHELL_CMD_NL"}; done
}

# shell_cmd_json <payload> <filter>...: SHELL_CMD_JSON[i] is what
# shell_cmd_json_one would set REPLY to for filter i, all from one jq. That
# holds when the payload is one JSON document whose fields are each a string
# or absent, with no NUL or \x1d in them, which is what Claude Code sends;
# for anything else (several documents, a broken one, a field of another
# type) it returns 1, and the caller reads each field with
# shell_cmd_json_one where it always did, so a malformed payload reads, and
# warns, as before.
# shellcheck disable=SC2034 # read by the hooks that source this file
shell_cmd_json() {
  local payload=$1 f prog="" out rest v i=0 sep=$'\x1d' cr=$'\r'
  shift
  for f in "$@"; do
    prog+="${prog:+, }[try (${f#cr:} // empty) catch \"\\u0000\"]"
  done
  SHELL_CMD_JSON=()
  out=$(jq -j "[$prog] | if all(.[]; length <= 1 and
      all(.[]; type == \"string\" and (explode | all(.[]; . != 0 and . != 29))))
    then \"\\u001d\" + (map(.[0] // \"\") | join(\"\\u001d\")) + \"\\u001d\" else \"!\" end" \
    <<<"$payload" 2>/dev/null) || return 1
  [ "${out:0:1}" = "$sep" ] || return 1
  rest=${out:1}
  for f in "$@"; do
    v=${rest%%"$sep"*}
    rest=${rest:${#v}+1}
    case $f in cr:*) v=${v//"$cr"/} ;; esac
    REPLY=$v
    shell_cmd_chomp
    SHELL_CMD_JSON[i]=$REPLY i=$((i + 1))
  done
  # More than one document.
  [ -z "$rest" ]
}

# shell_cmd_json_one <payload> <filter>: REPLY is
# $(jq -r '<filter> // empty' <<<"$payload" 2>/dev/null), and the status
# jq's; a filter written cr:<f> is read through tr -d '\r', for a jq.exe that
# ends lines with CR LF.
shell_cmd_json_one() {
  case $2 in
    cr:*) REPLY=$(jq -r "${2#cr:} // empty" <<<"$1" 2>/dev/null | tr -d '\r') ;;
    *) REPLY=$(jq -r "$2 // empty" <<<"$1" 2>/dev/null) ;;
  esac
}

# shell_cmd_squeeze <payload>: sets REPLY to the hook payload with the
# characters the scanner may take out of a word (quotes, escapes, line
# continuations) taken out, so a substring test on it misses nothing the
# scanner would find. Kept in bash: it runs before every shell call.
shell_cmd_squeeze() {
  REPLY=$1
  REPLY=${REPLY//'\\\n'/} REPLY=${REPLY//'`\n'/} REPLY=${REPLY//\\\"/} REPLY=${REPLY//\\\\/}
  REPLY=${REPLY//\`/} REPLY=${REPLY//\'/}
  local q
  for q in $'\xe2\x80\x98' $'\xe2\x80\x99' $'\xe2\x80\x9a' $'\xe2\x80\x9b' \
    $'\xe2\x80\x9c' $'\xe2\x80\x9d' $'\xe2\x80\x9e'; do
    REPLY=${REPLY//"$q"/}
  done
}

# shell_cmd_plain <tool> <scanned>: the names git and gh in the scanner's
# output, however the shell let them be spelled. Bracket classes, not sed's I
# flag: BSD sed has no I.
shell_cmd_plain() {
  local git='[Gg][Ii][Tt]' gh='[Gg][Hh]' exe='\.[Ee][Xx][Ee]'
  local -a ps=()
  if [ "$1" = PowerShell ]; then
    local loc='[Ll][Oo][Cc][Aa][Tt][Ii][Oo][Nn]' push='[Pp][Uu][Ss][Hh]'
    local cd_words="[Ss][Ee][Tt]-$loc|[Ss][Ll]|$push-$loc|${push}[Dd]|[Cc][Dd]|[Cc][Hh][Dd][Ii][Rr]"
    ps=(
      -e "s/&[[:space:]]*([^[:space:];&|]*[\\\\/])?($git|$gh)($exe)?([[:space:]]|\$)/\\& \\2\\4/g"
      -e "s/(^|[;&|({])([[:space:]]*)($cd_words)[[:space:]]+(-[A-Za-z]+(:|[[:space:]]+))?/\\1\\2cd /g"
      -e "s/(^|[;&|({[:space:]])$git([[:space:]]|\$)/\\1git\\2/g"
      -e "s/(^|[;&|({[:space:]])$gh([[:space:]]|\$)/\\1gh\\2/g"
    )
  fi
  # One sed for both: its expressions run in order on each line, as a pipe
  # of two would.
  sed -E ${ps[@]+"${ps[@]}"} \
    -e "s/(^|[;&|({[:space:]])([^[:space:];&|(){}\"']*[\\\\/])?($git)$exe([[:space:]]|\$)/\\1git\\4/g" \
    -e "s/(^|[;&|({[:space:]])([^[:space:];&|(){}\"']*[\\\\/])?($gh)$exe([[:space:]]|\$)/\\1gh\\4/g" \
    <<<"$2"
}

# shell_cmd_scan <tool>: stdin, the command as typed, read as shell_cmd_read_to
# describes, before the names are made plain. A quote that never closes is
# taken as a plain character, so it hides nothing after it.
shell_cmd_scan() {
  # PowerShell takes the curly quotes for quotes too; awk may count bytes, not
  # characters, so they become plain ones before it reads them.
  if [ "$1" = PowerShell ]; then
    sed -e $'s/\xe2\x80\x98/\'/g; s/\xe2\x80\x99/\'/g; s/\xe2\x80\x9a/\'/g; s/\xe2\x80\x9b/\'/g' \
      -e $'s/\xe2\x80\x9c/"/g; s/\xe2\x80\x9d/"/g; s/\xe2\x80\x9e/"/g' |
      awk -v ps=1 -v Q="'" "$SHELL_CMD_AWK"
  else
    awk -v ps=0 -v Q="'" "$SHELL_CMD_AWK"
  fi
}

# The scanner itself, kept in a variable so a caller can run awk on it with
# no shell function, and so no subshell, around it.
# shellcheck disable=SC2016 # awk's program: its $ are awk's, not the shell's
SHELL_CMD_AWK='
    # The frame of the command being read; nested saves and restores it
    # around a substitution. W: the word so far; INW: a word has begun (an
    # empty "" begins one); WQ: some of it was quoted; LINE: the words of the
    # line; SUBS: the substitutions it holds, to print before it; OUT: the
    # lines done; CMDPOS: the next word starts a command; DEPTH: ( open
    # inside a substitution; LASTW: the last word, unquoted. hd_*: the
    # here-documents opened on the current line, read at its end.
    BEGIN { DQ = "\""; BQ = "`"; SP = "\037"; OP = "\036"; hd_n = 0 }
    { sub(/\r$/, ""); text = text $0 "\n" }
    END { n = length(text); i = 1; printf "%s", scan("") }

    # lit: a character that quoting or an escape made part of a word.
    function lit(c) {
      if (c == " " || c == "\t" || c == "\n") return SP
      if (index(";&|()<>$" BQ, c)) return OP
      return c
    }
    function addc(s) { W = W s; INW = 1 }
    # tok: a word or an operator onto the line. A redirection is one word with
    # its fd and its target (2>&1, >/dev/null), so it is never read as a
    # separator or an argument: redir starts it, and the next word joins it.
    function tok(s) {
      if (GLUE) { LINE = LINE s; GLUE = 0; return }
      LINE = (LINE == "") ? s : LINE " " s
    }
    function redir(op,   fd) {
      if (INW && !WQ && W ~ /^([0-9]+|\*)$/) { fd = W; W = ""; INW = 0 }
      flush(); GLUE = 0; tok(fd op); GLUE = (op !~ /&[0-9]$/)
    }
    function flush() {
      if (!INW) return
      tok(W == "" ? OP : W)
      LASTW = WQ ? "" : W
      if (CMDPOS && !WQ && !ps && W ~ /^(if|then|do|else|elif|while|until|!|\{)$/) tok(";")
      else if (!(CMDPOS && W ~ /^[A-Za-z_][A-Za-z0-9_]*=/)) CMDPOS = 0
      W = ""; INW = 0; WQ = 0
    }
    function endline(   piece) {
      flush()
      piece = SUBS LINE
      sub(/ ; $/, "", piece)
      if (piece != "") OUT = (OUT == "") ? piece : OUT " ; " piece
      LINE = ""; SUBS = ""; CMDPOS = 1
    }
    # nested: the commands of a substitution, read from i to its end, run
    # before the line that holds it.
    function nested(stop,   sW, sI, sQ, sL, sS, sO, sC, sD, sX, sG, r) {
      sW = W; sI = INW; sQ = WQ; sL = LINE; sS = SUBS; sO = OUT; sC = CMDPOS; sD = DEPTH; sX = LASTW; sG = GLUE
      r = scan(stop)
      W = sW; INW = sI; WQ = sQ; LINE = sL; SUBS = sS; OUT = sO; CMDPOS = sC; DEPTH = sD; LASTW = sX; GLUE = sG
      if (r != "") SUBS = SUBS "( " r " ) ; "
    }
    # skip_parens: i moves past the ) that closes the ( at i.
    function skip_parens(   d, c) {
      d = 0
      while (i <= n) {
        c = substr(text, i++, 1)
        if (c == "(") d++
        else if (c == ")" && --d == 0) return
      }
    }
    # arith: the (( at i is arithmetic, closed by )); else it is two ( and
    # what is inside runs as commands, as in ((git push) ).
    # starts_sub: a $( that opens a command substitution, not arithmetic, is at i.
    function starts_sub() { return substr(text, i, 2) == "$(" && substr(text, i + 2, 1) != "(" }
    # arith_body: i moves past the ) that closes the ( at i, as skip_parens,
    # but a substitution inside still runs.
    function arith_body(   d, c) {
      d = 0
      while (i <= n) {
        c = substr(text, i, 1)
        if (starts_sub()) { i += 2; nested(")"); continue }
        if (c == BQ && !ps) { i++; nested(BQ); continue }
        i++
        if (c == "(") d++
        else if (c == ")" && --d == 0) return
      }
    }
    function arith(   i0, ok) {
      i0 = i; i++; skip_parens()
      ok = (substr(text, i, 1) == ")")
      i = i0
      return ok
    }
    function scan(stop) {
      W = ""; INW = 0; WQ = 0; LINE = ""; SUBS = ""; OUT = ""; CMDPOS = 1; DEPTH = 0; LASTW = ""; GLUE = 0
      while (i <= n) {
        if (ps ? ps_step(stop) : sh_step(stop)) { endline(); return OUT }
      }
      endline()
      return OUT
    }

    # dq: a double-quoted string from the quote at i; 0, with nothing
    # consumed, when it never closes. esc is the escape character.
    function dq(esc,   c, d, i0, sW, sS, sQ) {
      i0 = i; sW = W; sS = SUBS; sQ = WQ
      i++
      while (i <= n) {
        c = substr(text, i, 1)
        if (c == DQ && ps && substr(text, i + 1, 1) == DQ) { addc(DQ); i += 2; continue }
        if (c == DQ) { i++; INW = 1; WQ = 1; return 1 }
        if (c == esc) {
          d = substr(text, i + 1, 1)
          if (d == "\n") { i += 2; continue }
          if (ps || index("$" BQ DQ "\\", d)) { addc(lit(d)); i += 2; continue }
          addc(c); i++; continue
        }
        if (c == "$") { dollar(1); continue }
        if (c == BQ && !ps) { i++; nested(BQ); addc("$" OP); continue }
        addc(lit(c)); i++
      }
      i = i0; W = sW; SUBS = sS; WQ = sQ
      return 0
    }
    # dollar: the expansion that starts with the $ at i. One the hook cannot
    # know keeps its $, so a reader can tell it is not plain text.
    function dollar(inq,   d, j, seg) {
      d = substr(text, i + 1, 1)
      if (d == "(") {
        if (!ps && substr(text, i + 2, 1) == "(") {
          i++
          if (arith()) { arith_body(); addc("$" OP); return }
          i--
        }
        i += 2; nested(")"); addc("$" OP); return
      }
      if (d == "{") {
        j = brace_end(i + 2)
        if (!j) { addc("$"); i++; return }
        seg = substr(text, i, j - i)
        gsub(/[ \t\n]/, SP, seg); gsub(/[;&|()<>`'\''"]/, OP, seg)
        addc(seg)
        # A substitution in the default or replacement still runs.
        i += 2
        while (i < j - 1) {
          d = substr(text, i, 1)
          if (starts_sub()) { i += 2; nested(")"); continue }
          if (d == BQ && !ps) { i++; nested(BQ); continue }
          i += (d == "\\" && !ps) ? 2 : 1
        }
        if (i < j) i = j
        return
      }
      if (!inq && !ps && d == Q) {
        i += 2
        while (i <= n) {
          d = substr(text, i, 1)
          if (d == Q) { i++; WQ = 1; INW = 1; return }
          if (d == "\\") { addc(lit(substr(text, i + 1, 1))); i += 2; continue }
          addc(lit(d)); i++
        }
        return
      }
      if (!inq && !ps && d == DQ) { i++; if (!dq("\\")) addc("$"); return }
      addc("$"); i++
    }
    # brace_end: the index just past the } that closes a ${ whose body
    # starts at j, past quotes and nested ${ inside it; 0 when none does.
    function brace_end(j,   d, c, k) {
      d = 1
      while (j <= n) {
        c = substr(text, j, 1)
        if ((!ps && c == "\\") || (ps && c == BQ)) { j += 2; continue }
        if (c == Q || c == DQ) {
          k = index(substr(text, j + 1), c)
          if (!k) return 0
          j += k + 1; continue
        }
        if (c == "$" && substr(text, j + 1, 1) == "{") { d++; j += 2; continue }
        if (c == "}" && --d == 0) return j + 1
        j++
      }
      return 0
    }
    # single: a single-quoted string from the quote at i; PowerShell writes
    # a quote in it as two.
    function single(   j, c) {
      j = i + 1
      while (j <= n) {
        c = substr(text, j, 1)
        if (c == Q && ps && substr(text, j + 1, 1) == Q) { j += 2; continue }
        if (c == Q) break
        j++
      }
      if (j > n) { addc(Q); i++; return }
      seg = substr(text, i + 1, j - i - 1)
      if (ps) gsub(Q Q, Q, seg)
      gsub(/[ \t\n]/, SP, seg); gsub(/[;&|()<>$`]/, OP, seg)
      addc(seg); WQ = 1; i = j + 1
    }

    # sh_step: one step of bash; 1 when stop, the end of a substitution, is
    # reached.
    function sh_step(stop,   c, d, op) {
      c = substr(text, i, 1)
      if (c == "\\") {
        d = substr(text, i + 1, 1); i += 2
        if (d == "\n") return 0
        addc(d == "" ? c : lit(d)); WQ = 1; return 0
      }
      if (c == Q) { single(); return 0 }
      if (c == DQ) { if (!dq("\\")) { addc(c); i++ } ; return 0 }
      if (c == "$") { dollar(0); return 0 }
      if (c == BQ) {
        i++
        if (stop == BQ) return 1
        nested(BQ); addc("$" OP); return 0
      }
      if (c == "#" && !INW) { while (i <= n && substr(text, i, 1) != "\n") i++; return 0 }
      if (c == " " || c == "\t") { flush(); i++; return 0 }
      if (c == "\n") { flush(); i++; bodies(); endline(); return 0 }
      if (!index(";&|<>()", c)) { addc(c); i++; return 0 }
      d = substr(text, i + 1, 1)
      if ((c == "<" || c == ">") && d == "(") { i += 2; nested(")"); addc(OP); return 0 }
      if ((c == "<" || c == ">") && substr(text, i, 3) != "<<<" && substr(text, i, 2) != "<<") {
        op = c
        if (d == c || d == "&" || d == "|" || d == ">") op = c d
        i += length(op); redir(op); return 0
      }
      if (c == "&" && d == ">") {
        op = (substr(text, i + 2, 1) == ">") ? "&>>" : "&>"
        i += length(op); redir(op); return 0
      }
      flush()
      if (c == "(") {
        if ((CMDPOS || LASTW == "for") && d == "(" && arith()) { arith_body(); tok(OP); CMDPOS = 0; return 0 }
        tok(c); DEPTH++; CMDPOS = 1; i++; return 0
      }
      if (c == ")") {
        i++
        if (stop == ")" && DEPTH == 0) return 1
        DEPTH--; tok(c); return 0
      }
      if (c == "<" && substr(text, i, 3) == "<<<") { tok("<<<"); i += 3; return 0 }
      if (c == "<" && d == "<") {
        i += 2; op = "<<"
        if (substr(text, i, 1) == "-") { op = "<<-"; i++ }
        tok(op); heredoc(op == "<<-"); return 0
      }
      op = c
      if (d == c || (c == "|" && d == "&") || (c == ";" && d == "&")) op = c d
      if (op == ";;" && substr(text, i + 2, 1) == "&") op = ";;&"
      tok(op); i += length(op); CMDPOS = 1; return 0
    }
    # heredoc: the word after << names where a body ends; quoting any of it
    # means the body is not expanded.
    function heredoc(tabs,   c, w, quoted, j) {
      while (substr(text, i, 1) == " " || substr(text, i, 1) == "\t") i++
      w = ""; quoted = 0
      while (i <= n) {
        c = substr(text, i, 1)
        if (index(" \t\n;&|<>()", c)) break
        if (c == "\\") { w = w substr(text, i + 1, 1); i += 2; quoted = 1; continue }
        if (c == Q || c == DQ) {
          j = index(substr(text, i + 1), c)
          if (!j) break
          w = w substr(text, i + 1, j - 1); i += j + 1; quoted = 1; continue
        }
        w = w c; i++
      }
      if (w == "" && !quoted) return
      tok(w)
      hd_n++; hd_delim[hd_n] = w; hd_tabs[hd_n] = tabs; hd_exp[hd_n] = !quoted
    }
    # bodies: the bodies of the here-documents opened on the line just
    # ended. A body that is expanded still runs its substitutions.
    # The list is copied out and emptied first: a substitution in a body is
    # read by scan, which reads here-documents of its own.
    function bodies(   k, m, e, L) {
      m = hd_n; hd_n = 0
      for (k = 1; k <= m; k++) { bd[k] = hd_delim[k]; bt[k] = hd_tabs[k]; be[k] = hd_exp[k] }
      for (k = 1; k <= m; k++) {
        while (i <= n) {
          e = index(substr(text, i), "\n")
          L = e ? substr(text, i, e - 1) : substr(text, i)
          if (bt[k]) sub(/^\t+/, "", L)
          if (L == bd[k]) { i = e ? i + e : n + 1; break }
          if (be[k]) body_line()
          else i = e ? i + e : n + 1
        }
      }
    }
    function body_line(   c) {
      while (i <= n) {
        c = substr(text, i, 1)
        if (c == "\n") { i++; return }
        if (c == "\\") { i += 2; continue }
        if (starts_sub()) {
          i += 2; nested(")"); continue
        }
        if (c == BQ) { i++; nested(BQ); continue }
        i++
      }
    }

    # ps_step: one step of PowerShell.
    function ps_step(stop,   c, d, j, seg, op) {
      c = substr(text, i, 1)
      d = substr(text, i + 1, 1)
      if (c == BQ) {
        i += 2
        if (d == "\n") return 0
        addc(d == "" ? c : lit(d)); WQ = 1; return 0
      }
      if (c == Q) { single(); return 0 }
      if (c == "@" && !INW && (d == Q || d == DQ) && substr(text, i + 2, 1) == "\n") {
        j = index(substr(text, i + 3), "\n" d "@")
        if (j) {
          seg = substr(text, i + 3, j - 1)
          gsub(/[ \t\n]/, SP, seg); gsub(/[;&|()<>`]/, OP, seg)
          if (d == Q) gsub(/\$/, OP, seg)
          addc(seg); WQ = 1; i += j + 5; return 0
        }
      }
      if (c == DQ) { if (!dq(BQ)) { addc(c); i++ } ; return 0 }
      if (c == "@" && d == "(") c = "$"
      if (c == "$") { dollar(0); return 0 }
      if (c == "<" && d == "#") {
        j = index(substr(text, i + 2), "#>")
        i = j ? i + j + 3 : n + 1; return 0
      }
      if (c == "#" && !INW) { while (i <= n && substr(text, i, 1) != "\n") i++; return 0 }
      if (c == " " || c == "\t") { flush(); i++; return 0 }
      if (c == "\n") { i++; endline(); return 0 }
      if ((c == "{" || c == "}") && INW) { addc(c); i++; return 0 }
      if (!index(";&|>(){}", c)) { addc(c); i++; return 0 }
      if (c == ">") {
        op = (d == ">") ? ">>" : ">"
        if (substr(text, i + length(op), 1) == "&" && substr(text, i + length(op) + 1, 1) ~ /[0-9]/)
          op = op substr(text, i + length(op), 2)
        i += length(op); redir(op); return 0
      }
      flush()
      if (c == "(" || c == "{") { tok(c); DEPTH++; CMDPOS = 1; i++; return 0 }
      if (c == ")" || c == "}") {
        i++
        if (stop == ")" && c == ")" && DEPTH == 0) return 1
        DEPTH--; tok(c); return 0
      }
      op = (d == c) ? c d : c
      tok(op); i += length(op); CMDPOS = 1; return 0
    }
'

# resolve_to <p>: REPLY is the path as the shell would read it, as far as a
# hook can: ~ and $HOME expand, any other variable leaves it unknown (empty). A
# blank quoted into it is one again.
resolve_to() {
  REPLY=""
  local p=${1//$'\x1f'/ }
  # shellcheck disable=SC2016 # matching the literal text $HOME
  case $p in
    '~' | '$HOME' | '${HOME}') p=$HOME ;;
    \~/*) p="$HOME/${p#\~/}" ;;
    '$HOME/'*) p="$HOME/${p#\$HOME/}" ;;
    '${HOME}/'*) p="$HOME/${p#\$\{HOME\}/}" ;;
  esac
  case $p in *'$'* | '~'*) return ;; esac
  REPLY=$p
  shell_cmd_chomp
}

# walk_to <dir> <p>: REPLY is dir after a cd or git -C to p: an absolute p
# replaces it, a relative one is taken from it, and one resolve cannot read
# leaves it as it was. Absolute is /… or, on Windows, a drive: C:/… or C:\….
# WALKED says which: unread, absolute or relative.
walk_to() {
  local p
  resolve_to "$2"
  p=$REPLY
  case $p in
    '') REPLY=$1 WALKED=unread ;;
    /* | [A-Za-z]:[/\\]*) REPLY=$p WALKED=absolute ;;
    *) REPLY="$1/$p" WALKED=relative ;;
  esac
  shell_cmd_chomp
}

# git_subs_to <scanned> <cwd> <sub>: GIT_SUBS is one line for each git <sub>
# (an ERE: commit, push) the command runs: git, a tab, the directory it runs
# in, a tab, and its words after <sub>. A git <sub> is one at the start of a
# command, after assignments, a command that runs the rest (timeout, env,
# sudo, ...) and git's own options (SHELL_CMD_GIT_OPTS), so git stash push is
# not a push. One this cannot place has ? for git, for the caller to judge:
# after another command, where a quoted case left the reading in a pattern,
# run in another directory (env -C, sudo -D) or as another user (sudo, doas,
# whose git hooks are not these), or with git's config or repo set for it
# (-c, --config-env, --git-dir, --work-tree).
# The directory follows each cd, pushd and popd before it that runs in git's
# own shell, then each -C among git's own options, each taken from the one
# before. A ( ... ) is a subshell: what moves inside it stays inside; a case
# pattern's ) closes none. A cd in a pipeline or the background runs in a
# shell of its own and moves nothing. A bare cd goes home; cd -, a pushd or
# popd with +N or -N, and a path the hook cannot read leave the directory as
# it was, and so does a move to a directory that does not exist. Not followed:
# a cd inside a function. GIT_SUBS_LOST is 1 when a git <sub> runs after a move, or
# with a -C, that left the directory as it was for one of those reasons, so where
# it runs is not known; a later move to an absolute path ends that.
git_subs_to() {
  GIT_SUBS="" GIT_SUBS_LOST=""
  local dir=$2 lost="" was_lost="" w t depth=0 piped="" cases="" i
  local re="^([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*"
  re+="git(${SHELL_CMD_GIT_OPTS})[[:space:]]+($3)([[:space:]]|\$)"
  # The pushd stack, and what each open ( saved of the shell outside it.
  # \x1d joins a saved stack: no path a hook reads holds it. cases holds a
  # letter for each open case: p while a pattern is read, b in its body.
  local -a words=() seg=() stack=() saved_dir=() saved_stack=() saved_piped=() saved_lost=()
  read -ra words <<<"$1"
  # One past the end, a ; ends the last command.
  for ((i = 0; i <= ${#words[@]}; i++)); do
    w=${words[i]-;}
    case $w in
      '(' | ')' | '{' | '}' | ';' | '&&' | '||' | '&' | '|' | '|&' | ';;' | ';&' | ';;&') t=$w ;;
      *)
        if [ "${#seg[@]}" -eq 0 ]; then
          case $w in
            'case') cases+=p ;;
            'esac') cases=${cases%?} ;;
          esac
        fi
        seg+=("$w")
        continue
        ;;
    esac
    if [ "${cases: -1}" = p ]; then
      # A pattern: its ( and | are syntax, and its ) starts the body. A
      # quoted 'case' reads the same, so a git <sub> here is still printed.
      git_subs_unsure 0 || true
      [ "$t" != ')' ] || cases="${cases%?}b"
      seg=()
      continue
    fi
    git_subs_run
    seg=()
    case $t in
      '(')
        saved_dir[depth]=$dir saved_piped[depth]=$piped saved_lost[depth]=$lost
        git_subs_save_stack
        depth=$((depth + 1)) piped=""
        ;;
      ')')
        if [ "$depth" -gt 0 ]; then
          depth=$((depth - 1))
          dir=${saved_dir[depth]} piped=${saved_piped[depth]} lost=${saved_lost[depth]}
          IFS=$'\x1d' read -ra stack <<<"${saved_stack[depth]}"
        fi
        ;;
      '|' | '|&') piped=1 ;;
      ';;' | ';&' | ';;&') piped="" && [ "${cases: -1}" != b ] || cases="${cases%?}p" ;;
      ';' | '&&' | '||' | '&') piped="" ;;
    esac
  done
}

# git_subs_save_stack: in git_subs_to, the pushd stack into saved_stack[depth],
# joined by \x1d, as $(...) would leave it.
git_subs_save_stack() {
  local IFS=$'\x1d'
  REPLY="${stack[*]-}"
  shell_cmd_chomp
  saved_stack[depth]=$REPLY
}

# git_subs_run: in git_subs_to, the command in seg, which t ends: a move, or a
# git <sub> to print.
git_subs_run() {
  local w
  local -a args=()
  [ "${#seg[@]}" -gt 0 ] || return 0
  if [ -z "$piped" ] && [[ ${seg[0]} == cd || ${seg[0]} == pushd || ${seg[0]} == popd ]]; then
    case $t in '|' | '|&' | '&') return 0 ;; esac
    for w in "${seg[@]:1}"; do
      case $w in [0-9]*'>'* | [0-9]*'<'* | '>'* | '<'* | '&>'*) ;; *) args+=("$w") ;; esac
    done
    dir_move "${seg[0]}" ${args[@]+"${args[@]}"}
    return 0
  fi
  local k=0 n=${#seg[@]} wrapper unsure=""
  # Skipped before the command: assignments, and each command that runs the
  # rest of its words, with its options and the values they take.
  while [ "$k" -lt "$n" ]; do
    case ${seg[k]} in
      [A-Za-z_]*=*) k=$((k + 1)); continue ;;
      sudo | doas) wrapper=${seg[k]} unsure=1 ;;
      command | nohup | exec | time | env | nice | timeout | stdbuf) wrapper=${seg[k]} ;;
      *) break ;;
    esac
    k=$((k + 1))
    while [ "$k" -lt "$n" ] && [[ ${seg[k]} == -* ]]; do
      case $wrapper:${seg[k]} in
        env:-C | env:--chdir*) unsure=1 ;;
      esac
      case $wrapper:${seg[k]} in
        sudo:-[ughpCDrtUT] | exec:-a | nice:-n | timeout:-[sk] | env:-[uCS] | stdbuf:-[ioe]) k=$((k + 1)) ;;
      esac
      k=$((k + 1))
    done
    # timeout's first word is how long, not the command.
    [ "$wrapper" != timeout ] || k=$((k + 1))
  done
  if [ "$k" -lt "$n" ]; then
    w=${seg[k]}
    [[ $w != */git ]] || w=git
    git_subs_emit "${unsure:+?}" "$w" "${seg[@]:k+1}" && return 0
    git_subs_unsure $((k + 1)) && return 0
  fi
  [ -n "${wrapper-}" ] && git_subs_wrapped
  return 0
}

# git_subs_wrapped: in git_subs_to, a git <sub> that a wrapper's option value
# holds (env -S 'git push', its spaces read as \037), printed as ?.
git_subs_wrapped() {
  local j w
  for ((j = 1; j < ${#seg[@]}; j++)); do
    w=${seg[j]#--split-string=} w=${w#-S} w=${w//$'\037'/ }
    git_subs_emit '?' "$w" "${seg[@]:j+1}" && return 0
  done
  return 1
}

# git_subs_unsure <from>: in git_subs_to, a git <sub> in seg at or after word
# from, printed as ?; 1 when there is none.
git_subs_unsure() {
  local j
  for ((j = $1; j < ${#seg[@]}; j++)); do
    [[ ${seg[j]} == git || ${seg[j]} == */git ]] || continue
    git_subs_emit '?' git "${seg[@]:j+1}" && return 0
  done
  return 1
}

# git_config_keeps_push <key=value>: a -c setting that leaves a push going where
# the repo says, with its hooks. A list of what may pass: any other setting
# can name a remote, a URL rewrite or a hook, so it stays unread.
git_config_keeps_push() {
  case $1 in
    # How the pack is built, not where it goes. A shallow clone needs it to
    # push a thin pack, so agents type it on most pushes.
    push.negotiate=true | push.negotiate=false) return 0 ;;
  esac
  return 1
}

# git_subs_emit <kind> <words...>: in git_subs_to, add the words' git <sub>
# as kind (git when empty, ? when git's options set its config or repo),
# where it runs and what follows it; 1 when they are none.
git_subs_emit() {
  local kind=${1:-git} s rest gdir w skip="" git_lost=$lost
  local -a ws=()
  shift
  s="$*"
  [[ $s =~ $re ]] || return 1
  rest=${s:${#BASH_REMATCH[0]}}
  read -ra ws <<<"${BASH_REMATCH[2]}"
  gdir=$dir
  for w in ${ws[@]+"${ws[@]}"}; do
    case $skip in
      C)
        walk_to "$gdir" "$w"
        gdir=$REPLY skip=""
        [ "$WALKED" != absolute ] || git_lost=""
        [ "$WALKED" != unread ] && [ -d "$gdir" ] || git_lost=1
        continue
        ;;
      c) skip="" ; continue ;;
      cfg) skip="" ; git_config_keeps_push "$w" || kind='?' ; continue ;;
    esac
    case $w in
      -C) skip=C ;;
      -c) skip=cfg ;;
      --config-env | --git-dir | --work-tree) skip=c kind='?' ;;
      -c*) git_config_keeps_push "${w#-c}" || kind='?' ;;
      --config-env=* | --git-dir=* | --work-tree=*) kind='?' ;;
      --exec-path | --namespace) skip=c ;;
    esac
  done
  # shellcheck disable=SC2034 # read by the hooks that source this file
  [ -z "$git_lost" ] || GIT_SUBS_LOST=1
  GIT_SUBS+="$kind"$'\t'"${gdir:-.}"$'\t'"$rest"$'\n'
}

# git_sub_dir_to <scanned> <cwd> <sub>: REPLY is the directory the command's
# last git <sub> runs in, as git_subs_to reads it; cwd when it runs none.
git_sub_dir_to() {
  local last
  git_subs_to "$@"
  # The last line, as tail -n 1 takes it.
  last=${GIT_SUBS%"$SHELL_CMD_NL"}
  last=${last##*"$SHELL_CMD_NL"}
  last=${last#*$'\t'}
  if [ -n "$last" ]; then REPLY=${last%%$'\t'*}; else REPLY=$2; fi
  shell_cmd_chomp
}

# dir_move <cd|pushd|popd> [its words]: dir and stack, in git_subs_to, after
# that command, as bash runs it: pushd -n and popd -n change only the stack.
# A move to a directory that is not there fails, and the shell stays put.
dir_move() {
  local cmd=$1 t only_stack=""
  shift
  if [ "$cmd" = cd ]; then
    cd_target_to "$dir" "$@"
    t=$REPLY
    dir_move_lands "$t" && dir=$t
    return 0
  fi
  while [ $# -gt 0 ]; do
    case $1 in
      --) shift; break ;;
      -n) only_stack=1; shift ;;
      [+-]?*) lost=1 was_lost=1; return 0 ;;
      *) break ;;
    esac
  done
  # The stack may hold a directory from before a move that was not read.
  if [ -n "$was_lost" ] && { [ "$cmd" = popd ] || [ $# -eq 0 ] || [ -n "$only_stack" ]; }; then lost=1; fi
  case $cmd in
    pushd)
      if [ $# -eq 0 ]; then
        [ -z "$only_stack" ] && [ "${#stack[@]}" -gt 0 ] || return 0
        t=${stack[${#stack[@]} - 1]}
        stack[${#stack[@]} - 1]=$dir dir=$t
        return 0
      fi
      walk_to "$dir" "$1"
      t=$REPLY
      dir_move_lands "$t" || return 0
      if [ -n "$only_stack" ]; then stack+=("$t"); else stack+=("$dir") dir=$t; fi
      ;;
    popd)
      [ $# -eq 0 ] && [ "${#stack[@]}" -gt 0 ] || return 0
      [ -n "$only_stack" ] || dir=${stack[${#stack[@]} - 1]}
      unset "stack[${#stack[@]} - 1]"
      ;;
  esac
}

# dir_move_lands <dir>: in dir_move, the move walk_to just read ends in that
# directory; lost, in git_subs_to, is set when it was not read or is not there.
dir_move_lands() {
  if [ "$WALKED" = unread ] || [ ! -d "$1" ]; then
    lost=1 was_lost=1
  elif [ "$WALKED" = absolute ]; then
    lost=""
  fi
  [ -d "$1" ]
}

# git_push_remote_to <words after push> <dir>: REPLY is the remote that push
# sends to, as git picks it: the first word after push, else --repo, else
# dir's branch.<name>.pushRemote, remote.pushDefault, branch.<name>.remote,
# then origin. A URL or a path is kept as typed. Empty, and 1, when the shell
# picks it at run time ($), so a caller can fail closed.
git_push_remote_to() {
  local w skip="" arg="" repo="" b
  REPLY=""
  local -a args=()
  read -ra args <<<"$1"
  for w in ${args[@]+"${args[@]}"}; do
    case $skip in
      repo) repo=$w skip=""; continue ;;
      1) skip=""; continue ;;
    esac
    if redirect_alone "$w"; then skip=1; continue; fi
    case $w in
      [0-9]*'>'* | [0-9]*'<'* | '>'* | '<'* | '&>'* | '*>'*) ;;
      --repo) skip=repo ;;
      --repo=*) repo=${w#--repo=} ;;
      -o | --push-option | --receive-pack | --exec) skip=1 ;;
      -*) ;;
      *) arg=$w; break ;;
    esac
  done
  arg=${arg:-$repo}
  if [ -z "$arg" ]; then
    b=$(git -C "$2" symbolic-ref --short -q HEAD 2>/dev/null)
    arg=$({ [ -n "$b" ] && git -C "$2" config "branch.$b.pushRemote"; } ||
      git -C "$2" config remote.pushDefault ||
      { [ -n "$b" ] && git -C "$2" config "branch.$b.remote"; } || echo origin)
  fi
  # Expanded by the shell at run time: a variable, a brace or a glob.
  case $arg in *['$*?[{']*) return 1 ;; esac
  REPLY=${arg//$'\x1f'/ }
  shell_cmd_chomp
}

# redirect_alone <word>: true for a redirect whose target is the next word
# (> log, 2>> log), so that word is a file, not a remote or refspec.
redirect_alone() {
  [[ $1 =~ ^[0-9]*(\>\>?|\<|\>\&|\&\>\>?)$ ]]
}

# git_push_branches_to <words after push> <dir>: REPLY is the local branches
# that push sends, one a line: every refspec whose source is one, else the
# branch checked out. A delete or a tags-only push sends none. A refspec the
# shell expands at run time is taken for the branch checked out, the push it
# most often is.
git_push_branches_to() {
  local tags=0 all="" mirror="" dels="" src i out
  local -a words=()
  REPLY=""
  git_push_words "$1" || return 0
  # Indexed, not "${words[@]:1}": bash 3.2 calls an empty array unbound.
  for ((i = 1; i < ${#words[@]}; i++)); do
    src=${words[i]#+} src=${src%%:*} src=${src#refs/heads/}
    case $src in refs/tags/*) ;; *'*'*) all=1 ;; esac
  done
  # Every branch: --all and its kin, or a refspec with a glob.
  if [ -n "$all" ]; then
    REPLY=$(git -C "$2" for-each-ref --format='%(refname:short)' refs/heads/)
    return 0
  fi
  # symbolic-ref prints one line or none.
  for ((i = 1; i < ${#words[@]}; i++)); do
    src=${words[i]#+} src=${src%%:*} src=${src#refs/heads/}
    if [ -z "$src" ] || [ "$src" = HEAD ] || [ "$src" = @ ] || [[ $src == *'$'* ]]; then
      out=$(git -C "$2" symbolic-ref --short -q HEAD)
      [ -z "$out" ] || REPLY+=$out$'\n'
    elif git -C "$2" rev-parse -q --verify "refs/heads/$src" >/dev/null; then
      REPLY+=$src$'\n'
    fi
  done
  if [ "${#words[@]}" -lt 2 ] && [ "$tags" -eq 0 ] && [ -z "$dels" ]; then
    out=$(git -C "$2" symbolic-ref --short -q HEAD)
    [ -z "$out" ] || REPLY+=$out$'\n'
  fi
  shell_cmd_chomp
  return 0
}

# git_push_tags_to <words after push> <dir>: REPLY is the local tags that
# push sends, one a line, as refs/tags/<name>: every refspec whose source is
# one, or all of them with --tags, --mirror or a glob. A delete sends none.
git_push_tags_to() {
  local tags=0 all="" mirror="" dels="" src i
  local -a words=()
  REPLY=""
  git_push_words "$1" || return 0
  if [ "$tags" -eq 1 ] || [ -n "$mirror" ]; then
    REPLY=$(git -C "$2" for-each-ref --format='%(refname)' refs/tags/)
    return 0
  fi
  for ((i = 1; i < ${#words[@]}; i++)); do
    src=${words[i]#+} src=${src%%:*} src=${src#refs/tags/}
    [ -n "$src" ] || continue
    # A glob may match any tag; what came before it is printed too.
    if [[ $src == *'*'* ]]; then
      REPLY+=$(git -C "$2" for-each-ref --format='%(refname)' refs/tags/)
      shell_cmd_chomp
      return 0
    fi
    git -C "$2" rev-parse -q --verify "refs/tags/$src" >/dev/null && REPLY+="refs/tags/$src"$'\n'
  done
  shell_cmd_chomp
  return 0
}

# git_push_words <words after push>: in git_push_branches_to and
# git_push_tags_to, its remote and refspecs into words, and tags, all, mirror
# and dels (a refspec deletes a ref) set for its options; 1 when it deletes
# only.
git_push_words() {
  local w skip=0
  local -a args=()
  read -ra args <<<"$1"
  for w in ${args[@]+"${args[@]}"}; do
    if [ "$skip" -eq 1 ]; then skip=0; continue; fi
    if redirect_alone "$w"; then skip=1; continue; fi
    case ${w#+} in
      [0-9]*'>'* | [0-9]*'<'* | '>'* | '<'* | '&>'* | '*>'*) ;;
      --delete | -d) return 1 ;;
      # Deletes that one ref; the other refspecs still send theirs.
      :?*) dels=1 ;;
      # Every branch the remote also has: taken for every branch.
      :) all=1 ;;
      --mirror) all=1 mirror=1 ;;
      --all | --branches) all=1 ;;
      --tags) tags=1 ;;
      -o | --push-option | --repo | --receive-pack | --exec) skip=1 ;;
      -*) ;;
      *) words+=("$w") ;;
    esac
  done
  return 0
}

# cd_target_to <dir> [cd's words]: REPLY is dir after that cd.
cd_target_to() {
  local dir=$1
  shift
  while [ $# -gt 0 ]; do
    case $1 in --) shift; break ;; -?*) shift ;; *) break ;; esac
  done
  case ${1:-} in '') REPLY=$HOME WALKED=absolute ;; -) REPLY=$dir WALKED=unread ;; *) walk_to "$dir" "$1" ;; esac
  shell_cmd_chomp
}

# git_skips_hooks <bare> <commit|push>: the command's git commit (or push)
# passes --no-verify, any prefix of it git accepts, or commit's -n, so no git
# hook will see it and the Claude Code hook has to look instead.
git_skips_hooks() {
  local opts='(^|[[:space:]])(--no-v[a-z]*)([[:space:]=]|$)'
  [ "$2" = commit ] && opts='(^|[[:space:]])(--no-v[a-z]*|-[A-Za-z]*n[A-Za-z]*)([[:space:]=]|$)'
  local re="$2([[:space:]]+[^;&|]*)?" rest=$1 m pre
  if [ "${#1}" -ge 16384 ] || [[ $1 == *"$SHELL_CMD_NL"* ]] || ! shell_cmd_ascii "$1"; then
    grep -qE "$opts" <<<"$(grep -oE "$re" <<<"$1")"
    return
  fi
  # grep -o's matches, each from where the one before it ended; the
  # leftmost match starts where its text first appears.
  while [[ $rest =~ $re ]]; do
    m=${BASH_REMATCH[0]}
    [[ $m =~ $opts ]] && return 0
    pre=${rest%%"$m"*}
    rest=${rest:${#pre}+${#m}}
  done
  # grep reads the empty line that no match leaves.
  [[ "" =~ $opts ]]
}

# git_hooks_tampered <bare>: the command may change, for itself, which hooks
# git runs or what they see — an assignment before a command, env, export or
# unset, or git's -c / --config-env — so a git hook is not to be counted on.
git_hooks_tampered() {
  local assigns='(^|[;&|(]|&&|\|\|)[[:space:]]*[A-Za-z_][A-Za-z0-9_]*='
  shell_cmd_grep_q "$assigns|(^|[^A-Za-z0-9_./$SHELL_CMD_TEXT-])(env|export|unset)([[:space:]]|\$)" "$1" && return 0
  local opts='([[:space:]]+[^;&|[:space:]]+)*[[:space:]]+(-c|--config-env)([[:space:]=]|$)'
  shell_cmd_grep_q "(^|[^A-Za-z0-9_./$SHELL_CMD_TEXT-])git$opts" "$1"
}

# git_config_hook_runs <dir> <script> <event> [enabled]: Git 2.54+ runs
# config-based hooks, and one in <dir>'s config names <script> for <event>, so
# git itself handles it. With `enabled`, a hook turned off does not count; the
# secret scan leaves that out, since a repo that turned its scan off decided.
git_config_hook_runs() {
  local v maj min name list line out ascii="" re='^git version ([0-9]+)\.([0-9]+)'
  # Read once a run: what sed -nE 's/^git version ([0-9]+)\.([0-9]+).*/\1 \2/p'
  # prints first.
  if [ -z "${SHELL_CMD_GIT_VERSION+x}" ]; then
    SHELL_CMD_GIT_VERSION=""
    v=$(git --version 2>/dev/null)
    if [[ $v != *"$SHELL_CMD_NL"* ]] && shell_cmd_ascii "$v"; then
      [[ $v =~ $re ]] &&
        SHELL_CMD_GIT_VERSION="${BASH_REMATCH[1]} ${BASH_REMATCH[2]}"
    else
      SHELL_CMD_GIT_VERSION=$(sed -nE 's/^git version ([0-9]+)\.([0-9]+).*/\1 \2/p' <<<"$v")
    fi
  fi
  v=$SHELL_CMD_GIT_VERSION
  read -r maj min <<<"$v"
  [ -n "${maj:-}" ] && { [ "$maj" -gt 2 ] || { [ "$maj" -eq 2 ] && [ "$min" -ge 54 ]; }; } || return 1
  # The lines grep -F "$2" keeps, and then whether an event line is "$3"
  # (grep -qxF), read in bash where the text is plain ASCII.
  list=$(git -C "$1" config --get-regexp '^hook\..*\.command$' 2>/dev/null)
  [ -n "$list" ] || return 1
  if shell_cmd_ascii "$list"; then ascii=1; else list=$(grep -F "$2" <<<"$list"); fi
  [ -n "$list" ] || return 1
  while IFS= read -r line; do
    [ -z "$ascii" ] || [[ $line == *"$2"* ]] || continue
    read -r name _ <<<"$line"
    name=${name#hook.}
    name=${name%.command}
    out=$(git -C "$1" config --get-all "hook.$name.event" 2>/dev/null) || continue
    if shell_cmd_ascii "$out"; then
      [[ "$SHELL_CMD_NL$out$SHELL_CMD_NL" == *"$SHELL_CMD_NL$3$SHELL_CMD_NL"* ]] || continue
    else
      grep -qxF "$3" <<<"$out" || continue
    fi
    [ "${4:-}" = enabled ] && [ "$(git -C "$1" config --type=bool "hook.$name.enabled" 2>/dev/null)" = false ] &&
      continue
    return 0
  done <<<"$list"
  return 1
}
