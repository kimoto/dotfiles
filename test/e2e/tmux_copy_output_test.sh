#!/bin/bash
# e2e for prefix + Y (copy the last command's output): a real zsh with the
# repo .zshrc prints the OSC 133 marks, and a real client presses the key.
set -euo pipefail

DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
# shellcheck source=/dev/null
. "$DIR/tmux_e2e_helpers.sh"

need tmux
need zsh
need python3
ZSH_BIN="$(command -v zsh)"
# shellcheck disable=SC2034 # read by zsh_pane_cmd
REPO="$(cd "$DIR/../.." && pwd)"
echo "== $(tmux -V), $("$ZSH_BIN" --version) =="

SOCK="ci_tmux_copy_output_$$"
WORK="$(mktemp -d)"
CLIENT_PID=
private_tmux_tmpdir
cleanup() {
  exec 4>&- 2>/dev/null || true
  [ -n "$CLIENT_PID" ] && kill "$CLIENT_PID" 2>/dev/null || true
  tmux -L "$SOCK" kill-server 2>/dev/null || true
  rm -rf "$WORK"
  sweep_private_tmux_tmpdir
}
trap cleanup EXIT
# The owner's own counts would decide which tip shows, and this run would add to them.
export TMUX_USAGE_DIR="$WORK/usage"
t() { tmux -L "$SOCK" "$@"; }

t -f "$(tmux_conf_path)" new-session -d -s s -x 100 -y 20 "$(zsh_pane_cmd)" ||
  die "failed to start tmux session"
disable_continuum_restore "$SOCK"
mkfifo "$WORK/client"
python3 "$DIR/tmux_pty_client.py" "$SOCK" s 100 20 <"$WORK/client" &
CLIENT_PID=$!
exec 4>"$WORK/client"
i=0
until [ "$(t display -p -t s '#{session_attached}')" -ge 1 ]; do
  i=$((i + 1)); [ "$i" -lt 100 ] || die "client never attached"; sleep 0.1
done
CLIENT="$(t list-clients -F '#{client_name}')"

# A fixed two-line prompt, like the repo's, that says when a command is done:
# a count in it moves on with every prompt. Set ahead of .zshrc's own hooks, so
# the prompt mark is put on it.
# shellcheck disable=SC2016 # expanded by the zsh in the pane, not here
t send-keys 'N=0; e2e_n() { N=$((N + 1)); PROMPT="ready $N"$'"'\\n> '"' }' Enter
# shellcheck disable=SC2016 # expanded by the zsh in the pane, not here
t send-keys 'precmd_functions=(e2e_n $precmd_functions)' Enter
wait_for_pane "$SOCK" '^ready 1$'
N=1

# after <command> <expected>: run it, press prefix + Y, compare the buffer.
after() {
  N=$((N + 1))
  t send-keys "$1" Enter
  wait_for_pane "$SOCK" "^ready $N\$"
  press
  [ "$COPIED" = "$2" ] || die "after '$1' expected '$2', got '$COPIED'"
  [ "$(t display -p '#{pane_in_mode}')" = 0 ] || die "copy mode left open after '$1'"
}
press() {
  local i=0
  t set-buffer NOT_COPIED
  t send-keys -K -c "$CLIENT" C-t
  t send-keys -K -c "$CLIENT" Y
  while COPIED="$(t show-buffer)"; [ "$COPIED" = NOT_COPIED ] && [ "$i" -lt 10 ]; do
    i=$((i + 1)); sleep 0.1
  done
}

# A hand-made copy, before prefix + Y was ever pressed: the client is told of it.
t copy-mode
t send-keys -X begin-selection
t send-keys y
i=0
until grep -q 'message: .*prefix + Y ' < <(t show-messages -t "$CLIENT"); do
  i=$((i + 1)); [ "$i" -lt 50 ] || die "no tip after a copy by hand"; sleep 0.1
done
[[ "$(t show -sv @uses)" == *' tip-copy-output'* ]] || die "the shown tip was not counted"
echo "== a copy by hand names the quicker key =="

after 'print -l one "  two" "" three' "$(printf 'one\n  two\n\nthree')"
echo "== copies the output alone, without prompt or command =="
after 'seq 1 60' "$(seq 1 60)"
echo "== copies output longer than the screen =="
after 'print -n "a\nno newline"' "$(printf 'a\nno newline')"
echo "== keeps a last line that has no newline =="
after 'true' "$(printf 'a\nno newline')"
echo "== a command that printed nothing is passed over =="

# prefix + u after output longer than the screen: copy mode, on its first line,
# which is now the top line of the pane.
N=$((N + 1))
t send-keys 'seq 101 160' Enter
wait_for_pane "$SOCK" "^ready $N\$"
t send-keys -K -c "$CLIENT" C-t
t send-keys -K -c "$CLIENT" u
i=0
until [ "$(t display -p '#{pane_in_mode}')" = 1 ]; do
  i=$((i + 1)); [ "$i" -lt 50 ] || die "prefix + u did not open copy mode"; sleep 0.1
done
# The top line of the pane also carries copy mode's position indicator.
LINE="$(t display -p '#{copy_cursor_line}')"
[ "${LINE%% *}" = 101 ] || die "prefix + u stopped on '$LINE', not the output's first line"
[ "$(t display -p '#{copy_cursor_y}')" = 0 ] || die "the output's first line is not at the top of the pane"
[[ "$(t show -sv @uses)" == *' output-top'* ]] || die "prefix + u was not counted"
t send-keys -X cancel
echo "== prefix + u opens copy mode at the top of the last output =="

# Still running: its output has no end yet.
t send-keys 'print begun; read' Enter
wait_for_pane "$SOCK" '^begun$'
press
[ "$COPIED" = NOT_COPIED ] || die "copied from a running command: '$COPIED'"
[ "$(t display -p '#{pane_in_mode}')" = 0 ] || die "copy mode left open while a command runs"
echo "== a running command copies nothing =="

echo "PASS"
