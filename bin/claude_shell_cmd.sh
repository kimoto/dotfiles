#!/bin/bash
# The command a shell tool is about to run, read once the way the shell reads
# it, so the hooks' bash-shaped patterns see the words git and gh will get.
# This file is *sourced*, not executed, by the review gate, the secret scan,
# the privacy check and the PR reminder, so all four see the same command.
#
# shell_cmd_read <tool> <command> prints it on one line:
# - commands are joined by " ; ", and each word is printed with its quotes,
#   escapes and line continuations resolved: git 'pu'sh is git push;
# - a blank, a line break or a ;&|()<> that quoting made part of a word is
#   \x1f (a blank) or \x1e (the rest), so "a b" stays one word and a quoted
#   git push is not a push; a $ or ` that quoting made text is \x1e too, so a
#   $ left in the output is always an expansion the hook cannot know;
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
# The two bytes shell_cmd_read writes for text inside a word. A pattern that
# looks for the start of a word leaves them out of its boundary class, so a
# word quoted inside another is not one: [^A-Za-z0-9_$SHELL_CMD_TEXT-].
SHELL_CMD_TEXT=$'\x1f\x1e'

# git's own options in shell_cmd_read output, up to its subcommand: -C dir,
# -c x=y, --no-pager, and a redirection, which may sit anywhere in a command.
# shellcheck disable=SC2034 # read by the hooks that source this file
SHELL_CMD_GIT_OPTS='([[:space:]]+(-[^[:space:]]+([[:space:]]+[^[:space:]-][^[:space:]]*)?'
SHELL_CMD_GIT_OPTS+='|([0-9*]*[<>]|&>)[^[:space:]]*))*'

shell_cmd_read() {
  shell_cmd_plain "$1" "$(shell_cmd_scan "$1" <<<"$2")"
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
  local c=$2
  local git='[Gg][Ii][Tt]' gh='[Gg][Hh]' exe='\.[Ee][Xx][Ee]'
  if [ "$1" = PowerShell ]; then
    local loc='[Ll][Oo][Cc][Aa][Tt][Ii][Oo][Nn]' push='[Pp][Uu][Ss][Hh]'
    local cd_words="[Ss][Ee][Tt]-$loc|[Ss][Ll]|$push-$loc|${push}[Dd]|[Cc][Dd]|[Cc][Hh][Dd][Ii][Rr]"
    c=$(sed -E \
      -e "s/&[[:space:]]*([^[:space:];&|]*[\\\\/])?($git|$gh)($exe)?([[:space:]]|\$)/\\& \\2\\4/g" \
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

# shell_cmd_scan <tool>: stdin, the command as typed, read as shell_cmd_read
# describes, before the names are made plain. A quote that never closes is
# taken as a plain character, so it hides nothing after it.
shell_cmd_scan() {
  local ps=0
  [ "$1" = PowerShell ] && ps=1
  # PowerShell takes the curly quotes for quotes too; awk may count bytes, not
  # characters, so they become plain ones before it reads them.
  if [ "$ps" = 1 ]; then
    sed -e $'s/\xe2\x80\x98/\'/g; s/\xe2\x80\x99/\'/g; s/\xe2\x80\x9a/\'/g; s/\xe2\x80\x9b/\'/g' \
      -e $'s/\xe2\x80\x9c/"/g; s/\xe2\x80\x9d/"/g; s/\xe2\x80\x9e/"/g'
  else
    cat
  fi | awk -v ps="$ps" -v Q="'" '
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
      tok(W)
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
}

# resolve <p>: a path as the shell would read it, as far as a hook can: ~ and $HOME expand,
# any other variable leaves it unknown (empty). A blank quoted into it is one
# again.
resolve() {
  local p=${1//$'\x1f'/ }
  # shellcheck disable=SC2016 # matching the literal text $HOME
  case $p in
    '~' | '$HOME' | '${HOME}') p=$HOME ;;
    \~/*) p="$HOME/${p#\~/}" ;;
    '$HOME/'*) p="$HOME/${p#\$HOME/}" ;;
    '${HOME}/'*) p="$HOME/${p#\$\{HOME\}/}" ;;
  esac
  case $p in *'$'* | '~'*) return ;; esac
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


# git_subs <scanned> <cwd> <sub>: one line for each git <sub> (an ERE: commit,
# push) the command runs: git, a tab, the directory it runs in, a tab, and its
# words after <sub>. A git <sub> is one at the start of a command, after
# assignments, a command that runs the rest (timeout, env, sudo, ...) and
# git's own options (SHELL_CMD_GIT_OPTS), so git stash push is not a push.
# One this cannot place so prints ? for git, for the caller to judge: after
# another command, where a quoted case left the reading in a pattern, run in
# another directory (env -C, sudo -D) or as another user (sudo, doas, whose
# git hooks are not these), or with git's config or repo set for it (-c,
# --config-env, --git-dir, --work-tree).
# The directory follows each cd, pushd and popd before it that runs in git's
# own shell, then each -C among git's own options, each taken from the one
# before. A ( ... ) is a subshell: what moves inside it stays inside; a case
# pattern's ) closes none. A cd in a pipeline or the background runs in a
# shell of its own and moves nothing. A bare cd goes home; cd -, a pushd or
# popd with +N or -N, and a path the hook cannot read leave the directory as
# it was, and so does a move to a directory that does not exist. Not followed:
# a cd inside a function.
git_subs() {
  local dir=$2 w t depth=0 piped="" cases="" i
  local re="^([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*"
  re+="git(${SHELL_CMD_GIT_OPTS})[[:space:]]+($3)([[:space:]]|\$)"
  # The pushd stack, and what each open ( saved of the shell outside it.
  # \x1d joins a saved stack: no path a hook reads holds it. cases holds a
  # letter for each open case: p while a pattern is read, b in its body.
  local -a words=() seg=() stack=() saved_dir=() saved_stack=() saved_piped=()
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
        saved_dir[depth]=$dir saved_piped[depth]=$piped
        saved_stack[depth]=$(IFS=$'\x1d' && printf '%s' "${stack[*]-}")
        depth=$((depth + 1)) piped=""
        ;;
      ')')
        if [ "$depth" -gt 0 ]; then
          depth=$((depth - 1))
          dir=${saved_dir[depth]} piped=${saved_piped[depth]}
          IFS=$'\x1d' read -ra stack <<<"${saved_stack[depth]}"
        fi
        ;;
      '|' | '|&') piped=1 ;;
      ';;' | ';&' | ';;&') piped="" && [ "${cases: -1}" != b ] || cases="${cases%?}p" ;;
      ';' | '&&' | '||' | '&') piped="" ;;
    esac
  done
}

# git_subs_run: in git_subs, the command in seg, which t ends: a move, or a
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

# git_subs_wrapped: in git_subs, a git <sub> that a wrapper's option value
# holds (env -S 'git push', its spaces read as \037), printed as ?.
git_subs_wrapped() {
  local j w
  for ((j = 1; j < ${#seg[@]}; j++)); do
    w=${seg[j]#--split-string=} w=${w#-S} w=${w//$'\037'/ }
    git_subs_emit '?' "$w" "${seg[@]:j+1}" && return 0
  done
  return 1
}

# git_subs_unsure <from>: in git_subs, a git <sub> in seg at or after word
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

# git_subs_emit <kind> <words...>: in git_subs, print the words' git <sub>
# as kind (git when empty, ? when git's options set its config or repo),
# where it runs and what follows it; 1 when they are none.
git_subs_emit() {
  local kind=${1:-git} s rest gdir w skip=""
  local -a ws=()
  shift
  s="$*"
  [[ $s =~ $re ]] || return 1
  rest=${s:${#BASH_REMATCH[0]}}
  read -ra ws <<<"${BASH_REMATCH[2]}"
  gdir=$dir
  for w in ${ws[@]+"${ws[@]}"}; do
    case $skip in
      C) gdir=$(walk "$gdir" "$w") skip="" ; continue ;;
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
  printf '%s\t%s\t%s\n' "$kind" "${gdir:-.}" "$rest"
}

# git_sub_dir <scanned> <cwd> <sub>: the directory the command's last git
# <sub> runs in, as git_subs reads it; cwd when it runs none.
git_sub_dir() {
  local last
  last=$(git_subs "$@" | tail -n 1)
  last=${last#*$'\t'}
  if [ -n "$last" ]; then printf '%s\n' "${last%%$'\t'*}"; else printf '%s\n' "$2"; fi
}

# dir_move <cd|pushd|popd> [its words]: dir and stack, in git_subs, after
# that command, as bash runs it: pushd -n and popd -n change only the stack.
# A move to a directory that is not there fails, and the shell stays put.
dir_move() {
  local cmd=$1 t only_stack=""
  shift
  if [ "$cmd" = cd ]; then
    t=$(cd_target "$dir" "$@")
    [ -d "$t" ] && dir=$t
    return 0
  fi
  while [ $# -gt 0 ]; do
    case $1 in
      --) shift; break ;;
      -n) only_stack=1; shift ;;
      [+-]?*) return 0 ;;
      *) break ;;
    esac
  done
  case $cmd in
    pushd)
      if [ $# -eq 0 ]; then
        [ -z "$only_stack" ] && [ "${#stack[@]}" -gt 0 ] || return 0
        t=${stack[${#stack[@]} - 1]}
        stack[${#stack[@]} - 1]=$dir dir=$t
        return 0
      fi
      t=$(walk "$dir" "$1")
      [ -d "$t" ] || return 0
      if [ -n "$only_stack" ]; then stack+=("$t"); else stack+=("$dir") dir=$t; fi
      ;;
    popd)
      [ $# -eq 0 ] && [ "${#stack[@]}" -gt 0 ] || return 0
      [ -n "$only_stack" ] || dir=${stack[${#stack[@]} - 1]}
      unset "stack[${#stack[@]} - 1]"
      ;;
  esac
}

# git_push_remote <words after push> <dir>: the remote that push sends to, as
# git picks it: the first word after push, else --repo, else dir's
# branch.<name>.pushRemote, remote.pushDefault, branch.<name>.remote, then
# origin. A URL or a path prints as typed. Prints nothing when the shell picks
# it at run time ($), so a caller can fail closed.
git_push_remote() {
  local w skip="" arg="" repo="" b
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
  case $arg in *['$*?[{']*) return 0 ;; esac
  printf '%s\n' "${arg//$'\x1f'/ }"
}

# redirect_alone <word>: true for a redirect whose target is the next word
# (> log, 2>> log), so that word is a file, not a remote or refspec.
redirect_alone() {
  [[ $1 =~ ^[0-9]*(\>\>?|\<|\>\&|\&\>\>?)$ ]]
}

# git_push_branches <words after push> <dir>: the local branches that push
# sends: every refspec whose source is one, else the branch checked out. A
# delete or a tags-only push sends none. A refspec the shell expands at run
# time is taken for the branch checked out, the push it most often is.
git_push_branches() {
  local tags=0 all="" mirror="" dels="" src i
  local -a words=()
  git_push_words "$1" || return 0
  # Indexed, not "${words[@]:1}": bash 3.2 calls an empty array unbound.
  for ((i = 1; i < ${#words[@]}; i++)); do
    src=${words[i]#+} src=${src%%:*} src=${src#refs/heads/}
    case $src in refs/tags/*) ;; *'*'*) all=1 ;; esac
  done
  # Every branch: --all and its kin, or a refspec with a glob.
  if [ -n "$all" ]; then
    git -C "$2" for-each-ref --format='%(refname:short)' refs/heads/
    return 0
  fi
  for ((i = 1; i < ${#words[@]}; i++)); do
    src=${words[i]#+} src=${src%%:*} src=${src#refs/heads/}
    if [ -z "$src" ] || [ "$src" = HEAD ] || [ "$src" = @ ] || [[ $src == *'$'* ]]; then
      git -C "$2" symbolic-ref --short -q HEAD
    elif git -C "$2" rev-parse -q --verify "refs/heads/$src" >/dev/null; then
      printf '%s\n' "$src"
    fi
  done
  if [ "${#words[@]}" -lt 2 ] && [ "$tags" -eq 0 ] && [ -z "$dels" ]; then
    git -C "$2" symbolic-ref --short -q HEAD
  fi
  return 0
}

# git_push_tags <words after push> <dir>: the local tags that push sends, as
# refs/tags/<name>: every refspec whose source is one, or all of them with
# --tags, --mirror or a glob. A delete sends none.
git_push_tags() {
  local tags=0 all="" mirror="" dels="" src i
  local -a words=()
  git_push_words "$1" || return 0
  if [ "$tags" -eq 1 ] || [ -n "$mirror" ]; then
    git -C "$2" for-each-ref --format='%(refname)' refs/tags/
    return 0
  fi
  for ((i = 1; i < ${#words[@]}; i++)); do
    src=${words[i]#+} src=${src%%:*} src=${src#refs/tags/}
    [ -n "$src" ] || continue
    # A glob may match any tag.
    if [[ $src == *'*'* ]]; then
      git -C "$2" for-each-ref --format='%(refname)' refs/tags/
      return 0
    fi
    git -C "$2" rev-parse -q --verify "refs/tags/$src" >/dev/null && printf 'refs/tags/%s\n' "$src"
  done
  return 0
}

# git_push_words <words after push>: in git_push_branches and git_push_tags,
# its remote and refspecs into words, and tags, all, mirror and dels (a
# refspec deletes a ref) set for its options; 1 when it deletes only.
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

# cd_target <dir> [cd's words]: dir after that cd.
cd_target() {
  local dir=$1
  shift
  while [ $# -gt 0 ]; do
    case $1 in --) shift; break ;; -?*) shift ;; *) break ;; esac
  done
  case ${1:-} in '') printf '%s' "$HOME" ;; -) printf '%s' "$dir" ;; *) walk "$dir" "$1" ;; esac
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
  grep -qE "$assigns|(^|[^A-Za-z0-9_./$SHELL_CMD_TEXT-])(env|export|unset)([[:space:]]|\$)" <<<"$1" && return 0
  local opts='([[:space:]]+[^;&|[:space:]]+)*[[:space:]]+(-c|--config-env)([[:space:]=]|$)'
  grep -qE "(^|[^A-Za-z0-9_./$SHELL_CMD_TEXT-])git$opts" <<<"$1"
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
