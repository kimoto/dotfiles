#!/bin/bash
# Guard test for .vimrc, the fallback editor on machines without nvim: Vim must
# start completely clean with nothing but the OS's vim, and stay plugin-free.
# It installs nothing and touches no network, so it runs on every push.
set -euo pipefail

die() { echo "CI error: $*" >&2; exit 1; }
# shellcheck source=test/tmux_private_tmpdir.sh
. "$(dirname "$(readlink -f "$0")")/../tmux_private_tmpdir.sh"

command -v vim  >/dev/null 2>&1 || die "vim not installed"
command -v tmux >/dev/null 2>&1 || die "tmux not installed"

REPO="$PWD"
VIMRC="$REPO/.vimrc"
[ -f "$VIMRC" ] || die "no .vimrc in $REPO"

echo "== $(vim --version | head -1) =="

HOME_DIR="$(mktemp -d)"
SOCK="ci_vim_guard_$$"
private_tmux_tmpdir
cleanup() {
  local swept=0
  tmux -L "$SOCK" kill-server 2>/dev/null || true
  # The sweep first: a server revived in between could write there.
  sweep_private_tmux_tmpdir || swept=$?
  rm -rf "$HOME_DIR" 2>/dev/null || true
  return "$swept"
}
trap cleanup EXIT

cp "$VIMRC" "$HOME_DIR/.vimrc"
msgs="$HOME_DIR/messages.txt"

# Assert 1 (headless): startup yields no error messages, exits cleanly, and
# sources no script from $HOME besides .vimrc itself: a plugin, or a plugin
# manager, would show up there.
echo "== headless: startup must be clean and plugin-free =="
scripts="$HOME_DIR/scriptnames.txt"
# --not-a-term skips the two-second wait vim adds when stdin/stdout are not a tty.
HOME="$HOME_DIR" vim --not-a-term -N -u "$HOME_DIR/.vimrc" \
  -c 'set nomore' \
  -c "redir! > $msgs" -c 'silent messages' -c 'redir END' \
  -c "redir! > $scripts" -c 'silent scriptnames' -c 'redir END' \
  -c 'qall!' </dev/null >/dev/null 2>&1 || die "vim exited non-zero on startup"
echo "---- :messages ----"; cat "$msgs"; echo "-------------------"
if grep -nE "E[0-9]{2,}:|Not an editor command|Unknown function|Cannot find color scheme|Error detected" "$msgs"; then
  die "startup produced Vim errors"
fi
# :scriptnames shortens paths under $HOME to ~/, so match that form.
grep -qE ' ~/\.vimrc$' "$scripts" || die ":scriptnames does not list ~/.vimrc; the check below would prove nothing"
if grep -E ' ~/' "$scripts" | grep -vE ' ~/\.vimrc$'; then
  die "vim sourced a script from \$HOME besides .vimrc: .vimrc must load no plugins"
fi
echo "== headless startup clean and plugin-free =="

# Assert 2 (real terminal): no "Press ENTER" prompt or error wall, and Vim
# lands on a normal editing screen.
echo "== real-terminal: no Press-ENTER / error wall =="
tmux -L "$SOCK" new-session -d -x 120 -y 40 \
  "env HOME='$HOME_DIR' TERM=xterm-256color vim -N -u '$HOME_DIR/.vimrc'" ||
  die "failed to start tmux session"

screen=""
for _ in $(seq 1 50); do
  screen="$(tmux -L "$SOCK" capture-pane -p 2>/dev/null || true)"
  grep -qE '\[No Name\]|VIM - Vi IMproved' <<<"$screen" && break
  sleep 0.1
done
if grep -qiE 'Press ENTER|Not an editor command|E[0-9]{2,}:|Unknown function' <<<"$screen"; then
  echo "---- pane ----"; printf '%s\n' "$screen" >&2
  die "Vim showed an error / Press-ENTER prompt on startup"
fi
grep -qE '\[No Name\]|VIM - Vi IMproved' <<<"$screen" ||
  { echo "---- pane ----"; printf '%s\n' "$screen" >&2; die "Vim did not reach a normal startup screen"; }
tmux -L "$SOCK" send-keys ':qa!' Enter
echo "== real-terminal startup clean =="

edit() {
  HOME="$HOME_DIR" vim -Nu "$HOME_DIR/.vimrc" -i NONE -es "$@"
}

echo "== undo survives a restart in a fresh HOME =="
echo before >"$HOME_DIR/note"
edit -n "$HOME_DIR/note" -c 'call setline(1, "after")' -c 'noautocmd wq' || die "could not save note"
grep -qx after "$HOME_DIR/note" || die "note was not changed"
edit -n "$HOME_DIR/note" -c undo -c 'if getline(1) !=# "before" | cquit | endif' -c 'qa!' ||
  die "undo did not restore the original text after reopening"
[ -n "$(find "$HOME_DIR/.vim/undo" -type d -perm 0700)" ] || die "undo directory is not private"

echo "== backups survive matching basenames =="
mkdir "$HOME_DIR/tmp" "$HOME_DIR/a" "$HOME_DIR/b"
echo first >"$HOME_DIR/a/same"
echo second >"$HOME_DIR/b/same"
# Vim skips backups under /tmp, where mktemp usually puts this fixture.
edit "$HOME_DIR/a/same" "$HOME_DIR/b/same" -c 'set backupskip=' \
  -c 'argdo call setline(1, "new") | noautocmd write' -c qa || die "could not write both files"
grep -qx first "$HOME_DIR"/tmp/* || die "lost the first backup"
grep -qx second "$HOME_DIR"/tmp/* || die "lost the second backup"

echo "== filetype indent stays in its buffer =="
touch "$HOME_DIR/x.rb" "$HOME_DIR/y.unknown" "$HOME_DIR/x.html"
edit "$HOME_DIR/x.rb" "$HOME_DIR/y.unknown" "$HOME_DIR/x.html" \
  -c 'if &tabstop != 2 | cquit | endif' -c next \
  -c 'if &tabstop != 4 | cquit | endif' -c 'let sw = &g:shiftwidth' -c next \
  -c 'if &shiftwidth != 4 || &g:shiftwidth != sw | cquit | endif' -c qa ||
  die "filetype indentation changed the defaults for other buffers"

echo "PASS"
