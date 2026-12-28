#!/bin/sh
# Pipe tmux's copy-mode selection to the first working clipboard tool.
#
# Kept out of .tmux.conf because a `cmd1 || cmd2` pipeline shares one stdin:
# when an earlier tool (such as wl-copy) reads the text and then fails, the
# next tool sees EOF. Holding stdin in a temp file gives every fallback the
# exact bytes — UTF-8, blank lines and trailing newlines included — and runs
# only when copying, never at tmux startup.
#
# Provider order: pbcopy (macOS), wl-copy (Wayland), xclip (X11), clip.exe
# (WSL). Exits 0 when none works so copy-pipe still fills the tmux buffer and
# OSC52 (set-clipboard on) handles the outer terminal.
set -eu

tmp_dir=${TMPDIR:-/tmp}
# Explicit XXXXXX template: works on both BSD mktemp (macOS) and GNU mktemp.
tmp=$(mktemp "${tmp_dir%/}/tmux_copy.XXXXXX" 2>/dev/null) || exit 0
trap 'rm -f "$tmp"' EXIT
trap 'exit 130' INT HUP TERM

cat >"$tmp" || exit 0

try_copy() {
  command -v "$1" >/dev/null 2>&1 || return 1
  "$@" <"$tmp" >/dev/null 2>&1
}

try_copy pbcopy && exit 0
try_copy wl-copy && exit 0
try_copy xclip -selection clipboard -in && exit 0
try_copy clip.exe && exit 0
exit 0
