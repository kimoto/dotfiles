#!/bin/bash
# Interactive end-to-end test for tmux copy-mode (vi) and clipboard fallback.
# When a pane is in copy-mode, send-keys is interpreted by tmux's copy-mode-vi
# key table (not the program in the pane), so sent `v`/`y` and client `C-t Y`
# exercise the real bindings and copy-command from .tmux.conf.
#
# Runs under a scratch HOME whose bin/ points to this checkout and overrides
# the session PATH with minimal stub directories so real clipboard tools on
# the host machine (macOS pbcopy, Linux xclip/wl-copy) never answer instead.
set -euo pipefail

DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO="$(cd "$DIR/../.." && pwd)"
# shellcheck source=/dev/null
. "$DIR/tmux_e2e_helpers.sh"

need tmux
need python3
need cmp
echo "== $(tmux -V) =="

CONF="$(tmux_conf_path)"
echo "== copy-mode bindings from: $CONF =="

SOCK="ci_tmux_copy_$$"
WORK="$(mktemp -d)"
CLIENT_PID=
private_tmux_tmpdir
cleanup() {
  local swept=0
  exec 4>&- 2>/dev/null || true
  [ -n "$CLIENT_PID" ] && kill "$CLIENT_PID" 2>/dev/null || true
  tmux -L "$SOCK" kill-server 2>/dev/null || true
  # The sweep first: a server revived in between could write under $WORK.
  sweep_private_tmux_tmpdir || swept=$?
  rm -rf "$WORK"
  return "$swept"
}
trap cleanup EXIT

FAKE_HOME="$WORK/home"
mkdir -p "$FAKE_HOME"
ln -s "$REPO/bin" "$FAKE_HOME/bin"

# Minimal PATH holding only the utilities copy-command and the stand-ins use,
# so host clipboard tools (such as macOS /usr/bin/pbcopy) cannot intervene.
make_stub_dir() {
  local dir="$1" tool
  mkdir -p "$dir"
  for tool in sh cat mktemp rm mv date sed awk tmux; do
    ln -s "$(command -v "$tool")" "$dir/$tool"
  done
}

wait_for_file() {
  local path="$1" label="$2" i=0
  while [ "$i" -lt 50 ]; do
    [ -f "$path" ] && return 0
    i=$((i + 1)); sleep 0.1
  done
  die "timed out waiting for $label ($path)"
}

PATH_NONE="$WORK/path_none"
make_stub_dir "$PATH_NONE"

PATH_FALLBACK="$WORK/path_fallback"
make_stub_dir "$PATH_FALLBACK"
cat >"$PATH_FALLBACK/wl-copy" <<EOF
#!/bin/sh
cat >'$WORK/wl_seen.tmp' && mv '$WORK/wl_seen.tmp' '$WORK/wl_seen'
exit 1
EOF
cat >"$PATH_FALLBACK/xclip" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >'$WORK/xclip_args'
cat >'$WORK/xclip_out.tmp' && mv '$WORK/xclip_out.tmp' '$WORK/xclip_out'
EOF
cat >"$PATH_FALLBACK/clip.exe" <<EOF
#!/bin/sh
: >'$WORK/clip_called'
cat >/dev/null
EOF
chmod +x "$PATH_FALLBACK/wl-copy" "$PATH_FALLBACK/xclip" "$PATH_FALLBACK/clip.exe"

PATH_WL_OK="$WORK/path_wl_ok"
make_stub_dir "$PATH_WL_OK"
cat >"$PATH_WL_OK/wl-copy" <<EOF
#!/bin/sh
cat >'$WORK/wl_ok_out.tmp' && mv '$WORK/wl_ok_out.tmp' '$WORK/wl_ok_out'
EOF
cat >"$PATH_WL_OK/xclip" <<EOF
#!/bin/sh
: >'$WORK/wl_ok_xclip_called'
cat >/dev/null
EOF
cat >"$PATH_WL_OK/clip.exe" <<EOF
#!/bin/sh
: >'$WORK/wl_ok_clip_called'
cat >/dev/null
EOF
chmod +x "$PATH_WL_OK/wl-copy" "$PATH_WL_OK/xclip" "$PATH_WL_OK/clip.exe"

HOME="$FAKE_HOME" tmux -u -L "$SOCK" -f "$CONF" new-session -d -s s -x 120 -y 30 /bin/sh -i ||
  die "failed to start tmux"
disable_continuum_restore "$SOCK"
# Session PATH overrides the global PATH that .tmux.conf's if-shell sets.
tmux -L "$SOCK" set-environment -t s PATH "$PATH_NONE"

# 1) With no clipboard tool at all, v/e/y still lands in tmux's paste buffer.
#    Default vi `v` is rectangle-toggle, so this also proves .tmux.conf's rebind.
tmux -L "$SOCK" send-keys 'printf "ALPHA BRAVO CHARLIE\n"' Enter
wait_for_pane "$SOCK" 'ALPHA BRAVO CHARLIE'
echo "== marker line rendered =="

tmux -L "$SOCK" copy-mode
tmux -L "$SOCK" send-keys -X search-backward "BRAVO"
tmux -L "$SOCK" send-keys v
tmux -L "$SOCK" send-keys e
tmux -L "$SOCK" send-keys y

got=""
for _ in $(seq 1 50); do
  got="$(tmux -L "$SOCK" show-buffer 2>/dev/null || true)"
  [ "$got" = "BRAVO" ] && break
  sleep 0.1
done
[ "$got" = "BRAVO" ] || die "expected yanked buffer 'BRAVO', got '${got:-<empty>}'"
echo "== no clipboard tool: copy-mode v/y still yanked 'BRAVO' into tmux buffer =="

# 2) wl-copy reads everything and fails -> xclip gets the full text unchanged
#    (Japanese, blank line, trailing newlines), and clip.exe is not called.
tmux -L "$SOCK" set-environment -t s PATH "$PATH_FALLBACK"
printf '日本語テスト\n\n最終行\n\n' >"$WORK/expected"
tmux -L "$SOCK" send-keys "printf 'MARK_START\n'; cat '$WORK/expected'; printf 'MARK_END\n'" Enter
wait_for_pane "$SOCK" '^MARK_END$'

tmux -L "$SOCK" copy-mode
tmux -L "$SOCK" send-keys -X search-backward "MARK_START"
tmux -L "$SOCK" send-keys j V j j j y

wait_for_file "$WORK/xclip_out" "xclip fallback output"
wait_for_file "$WORK/wl_seen" "wl-copy input capture"
sleep 0.2
cmp "$WORK/expected" "$WORK/wl_seen" || die "wl-copy did not read the full text before failing"
cmp "$WORK/expected" "$WORK/xclip_out" || die "xclip input differed from expected text"
[ "$(cat "$WORK/xclip_args")" = "-selection clipboard -in" ] ||
  die "unexpected xclip args: $(cat "$WORK/xclip_args")"
[ ! -e "$WORK/clip_called" ] || die "clip.exe was called after xclip succeeded"
tmux -L "$SOCK" save-buffer "$WORK/buf"
cmp "$WORK/expected" "$WORK/buf" || die "tmux buffer differed from expected text"
echo "== y: wl-copy failed after reading -> xclip got full Japanese/blank/trailing-newline text =="

# 3) Once wl-copy succeeds, xclip and clip.exe are not called.
tmux -L "$SOCK" set-environment -t s PATH "$PATH_WL_OK"
tmux -L "$SOCK" copy-mode
tmux -L "$SOCK" send-keys -X search-backward "MARK_START"
tmux -L "$SOCK" send-keys j V j j j y

wait_for_file "$WORK/wl_ok_out" "wl-copy success output"
sleep 0.2
cmp "$WORK/expected" "$WORK/wl_ok_out" || die "wl-copy output differed from expected text"
[ ! -e "$WORK/wl_ok_xclip_called" ] || die "xclip was called after wl-copy succeeded"
[ ! -e "$WORK/wl_ok_clip_called" ] || die "clip.exe was called after wl-copy succeeded"
echo "== y: wl-copy succeeded -> xclip and clip.exe not called =="

# 4) C-t Y (prefix + Y) uses the same copy-command fallback path.
rm -f "$WORK/wl_seen" "$WORK/xclip_out" "$WORK/xclip_args" "$WORK/clip_called"
tmux -L "$SOCK" set-environment -t s PATH "$PATH_FALLBACK"
mkfifo "$WORK/client"
HOME="$FAKE_HOME" python3 "$DIR/tmux_pty_client.py" "$SOCK" s 120 30 <"$WORK/client" &
CLIENT_PID=$!
exec 4>"$WORK/client"
i=0
until [ "$(tmux -L "$SOCK" display -p -t s '#{session_attached}')" -ge 1 ]; do
  i=$((i + 1)); [ "$i" -lt 100 ] || die "client never attached"; sleep 0.1
done
CLIENT="$(tmux -L "$SOCK" list-clients -F '#{client_name}')"

{
  printf '\033]133;A\007prompt1\n\033]133;C\007日本語出力\n\n二行目\n'
  printf '\033]133;D;0\007\033]133;A\007prompt2\n'
} >"$WORK/osc_out"
tmux -L "$SOCK" send-keys "cat '$WORK/osc_out'" Enter
wait_for_pane "$SOCK" '^prompt2$'

tmux -L "$SOCK" send-keys -K -c "$CLIENT" C-t
tmux -L "$SOCK" send-keys -K -c "$CLIENT" Y

wait_for_file "$WORK/xclip_out" "xclip fallback output after C-t Y"
wait_for_file "$WORK/wl_seen" "wl-copy input capture after C-t Y"
sleep 0.2
tmux -L "$SOCK" save-buffer "$WORK/y_buf"
grep -q '日本語出力' "$WORK/y_buf" || die "C-t Y buffer missing expected Japanese output"
grep -q '二行目' "$WORK/y_buf" || die "C-t Y buffer missing second line"
cmp "$WORK/y_buf" "$WORK/wl_seen" || die "C-t Y: wl-copy did not read full output"
cmp "$WORK/y_buf" "$WORK/xclip_out" || die "C-t Y: xclip input differed from tmux buffer"
[ ! -e "$WORK/clip_called" ] || die "C-t Y: clip.exe was called after xclip succeeded"
echo "== C-t Y: uses the same copy-command fallback path =="

echo "PASS"
