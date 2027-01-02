#!/bin/bash
# End-to-end test for config/tmux-agent-status: runs the real hook script
# (scripts/hook.sh, which drives scripts/state.sh) against a real tmux server
# loaded with the repo .tmux.conf and asserts every layer — pane option and
# border override, the recomputed window color, the resync hooks, and the
# rendered status formats. A second tmux drives the switcher as a client.
set -euo pipefail

DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
PLUGIN="$(cd "$DIR/../../config/tmux-agent-status" && pwd)"
# shellcheck source=/dev/null
. "$DIR/tmux_e2e_helpers.sh"

need tmux
echo "== $(tmux -V) =="

CONF="$(tmux_conf_path)"
echo "== conf under test: $CONF =="

# Pick an available UTF-8 locale (Linux: C.utf8, macOS: en_US.UTF-8) — under
# a non-UTF-8 locale tmux renders the multibyte ✳ marker as '_'.
UTF8_LOCALE="$(locale -a 2>/dev/null | grep -iE '^(C|en_US)\.utf-?8$' | head -n1 || true)"
[ -n "$UTF8_LOCALE" ] || UTF8_LOCALE=en_US.UTF-8
export LC_ALL="$UTF8_LOCALE" LANG="$UTF8_LOCALE"

RED="#dc322f"
YELLOW="#b58900"

SOCK="ci_agent_status_$$"
OUTER="${SOCK}_outer"
SESS="INDCHECK"
private_tmux_tmpdir
export TMUX_USAGE_DIR="$TMUX_TMPDIR/usage"
cleanup() {
  tmux -L "$SOCK" kill-server 2>/dev/null || true
  tmux -L "$OUTER" kill-server 2>/dev/null || true
  sweep_private_tmux_tmpdir
}
trap cleanup EXIT

tmux -L "$SOCK" -f "$CONF" new-session -d -s "$SESS" -x 200 -y 50 || die "failed to start tmux"
disable_continuum_restore "$SOCK"

SOCK_PATH="$(tmux -L "$SOCK" display-message -p '#{socket_path}')"
PANE1="$(tmux -L "$SOCK" display-message -p '#{pane_id}')"

# Run the hook the way an agent does: a plain child process that only knows
# it is inside tmux via $TMUX / $TMUX_PANE, given the event name. ind maps the
# three states onto one event each.
hook() { TMUX="$SOCK_PATH,0,0" TMUX_PANE="$2" "$PLUGIN/scripts/hook.sh" "$1"; }
ind() {
  case "$1" in
    waiting) hook Notification "$2" ;;
    done) hook Stop "$2" >/dev/null ;;
    clear) hook PreToolUse "$2" ;;
  esac
}

opt() { tmux -L "$SOCK" show-options -gqv "$1"; }
pane_state() { tmux -L "$SOCK" show-options -pqv -t "$1" @agent_state; }
pane_border() { tmux -L "$SOCK" show-options -pqv -t "$1" pane-border-style; }
win_color() { tmux -L "$SOCK" show-options -wqv -t "$1" @agent_color; }
expand_at() { tmux -L "$SOCK" display-message -p -t "$1" "$2" 2>/dev/null | tr -d '\000'; }
# Hook-driven recomputes are deferred (run-shell -b); poll briefly.
wait_win_color() { # <target> <expected> <label>
  local i=0
  while [ "$i" -lt 20 ]; do
    [ "$(win_color "$1")" = "$2" ] && return 0
    i=$((i + 1)); sleep 0.1
  done
  die "$3: expected '$2', got '$(win_color "$1")'"
}

# 0) bell must outrank the indicator, and the resync hooks must be registered
#    (window-layout-changed is window-scoped -gw; window-linked is -g).
case "$(opt window-status-format)" in
  *'fg=#{?window_bell_flag,#dc322f,'*) ;;
  *) die "bell: window_bell_flag no longer outranks @agent_color in window-status-format" ;;
esac
echo "== bell keeps priority over the indicator =="
grep -q 'window-layout-changed.*@agent_color' < <(tmux -L "$SOCK" show-hooks -gw) \
  || die "hooks: window-layout-changed does not recompute @agent_color"
grep -q 'window-linked.*@agent_color' < <(tmux -L "$SOCK" show-hooks -g) \
  || die "hooks: window-linked does not recompute @agent_color"
echo "== layout/linked resync hooks are registered =="

# 1) waiting -> red border, red window color, red + ✳ in the formats.
ind waiting "$PANE1"
[ "$(pane_state "$PANE1")" = "waiting" ] \
  || die "waiting: @agent_state expected 'waiting', got '$(pane_state "$PANE1")'"
grep -qF "$RED" < <(pane_border "$PANE1") || die "waiting: pane-border-style not overridden to $RED"
[ "$(win_color "$PANE1")" = "$RED" ] || die "waiting: window color expected $RED, got '$(win_color "$PANE1")'"
grep -qF "$RED" < <(expand_at "$PANE1" "$(opt window-status-format)") \
  || die "waiting: window-status-format did not render $RED"
grep -qF "$RED" < <(expand_at "$PANE1" "$(opt window-status-current-format)") \
  || die "waiting: window-status-current-format did not render $RED"
grep -qF "✳" < <(expand_at "$PANE1" "$(opt window-status-current-format)") \
  || die "waiting: window-status-current-format did not render the ✳ marker"
echo "== waiting colors the pane border and window entry red =="

# 2) done -> the same pane flips to yellow.
ind 'done' "$PANE1"
[ "$(win_color "$PANE1")" = "$YELLOW" ] \
  || die "done: window color expected $YELLOW, got '$(win_color "$PANE1")'"
grep -qF "$YELLOW" < <(pane_border "$PANE1") || die "done: pane-border-style not overridden to $YELLOW"
echo "== done colors it yellow =="

# 3) two panes in one window: a waiting (red) pane outranks a done (yellow) one.
tmux -L "$SOCK" split-window -d -t "$SESS"
PANE2="$(tmux -L "$SOCK" list-panes -t "$SESS" -F '#{pane_id}' | grep -v "^$PANE1\$" | head -n1)"
ind waiting "$PANE2"
[ "$(win_color "$PANE1")" = "$RED" ] || die "priority: red pane should win over yellow, got '$(win_color "$PANE1")'"
echo "== red beats yellow across panes =="

# 4) the hooks recompute both windows when a pane moves, so the color follows
#    the pane. join-pane on purpose: tmux 3.7 crashes on ANY break-pane, even
#    with an empty config (verified with a variant matrix in CI).
tmux -L "$SOCK" new-window -d -t "$SESS"
WIN2="$(tmux -L "$SOCK" list-windows -t "$SESS" -F '#{window_id}' | tail -n1)"
tmux -L "$SOCK" join-pane -d -s "$PANE2" -t "$WIN2"
wait_win_color "$PANE1" "$YELLOW" "move: origin window should fall back to yellow"
wait_win_color "$PANE2" "$RED" "move: the red state should follow the moved pane"
echo "== the indicator follows a moved pane; no stale window color =="

# 5) clear -> everything back to the defaults; a second clear is a no-op.
ind clear "$PANE2"
[ -z "$(win_color "$PANE2")" ] || die "clear: pane 2 window color should be empty"
ind clear "$PANE1"
[ -z "$(pane_state "$PANE1")" ] || die "clear: @agent_state should be unset"
[ -z "$(pane_border "$PANE1")" ] || die "clear: pane 1 border override should be gone"
grep -qF "#586e75" < <(expand_at "$PANE1" "$(opt window-status-format)") \
  || die "clear: window-status-format did not fall back to the default fg"
if grep -qF "✳" < <(expand_at "$PANE1" "$(opt window-status-current-format)"); then
  die "clear: the ✳ marker is still rendered"
fi
ind clear "$PANE1" || die "clear: repeated clear should stay exit 0"
echo "== clear restores the default colors =="

# 6) outside tmux the hook is a silent no-op (Stop still answers Codex's "{}").
out="$(env -u TMUX -u TMUX_PANE "$PLUGIN/scripts/hook.sh" Notification 2>&1)" \
  || die "outside tmux: expected exit 0"
[ -z "$out" ] || die "outside tmux: expected no output, got '$out'"
echo "== outside tmux it is a silent no-op =="

# 7) Hold the first row as fzf would, then close window 2 before accepting it.
# The waiting pane moves from 3 to 2 and a different pane takes its old number.
cat >"$TMUX_TMPDIR/fzf" <<'EOF'
#!/bin/sh
set -eu
IFS= read -r pick
printf '%s\n' "$@" >"$TMUX_TMPDIR/fzf-args"
tmux kill-window -t :2
printf '%s\n' "$pick"
EOF
chmod +x "$TMUX_TMPDIR/fzf"
tmux -L "$SOCK" set-environment -t "$SESS" PATH "$TMUX_TMPDIR:$PATH"
picked="$(tmux -L "$SOCK" new-window -dP -F '#{pane_id}' 'echo SWITCHED; sleep 60')"
tmux -L "$SOCK" new-window -d 'echo SWITCHED; sleep 60'
ind waiting "$picked"

# Keys sent to the outer pane reach the inner client's prefix table.
tmux -L "$OUTER" -f /dev/null new-session -d -x 200 -y 50 "tmux -L '$SOCK' attach -t '$SESS'"
wait_for_pane "$OUTER" "$SESS"
tmux -L "$OUTER" send-keys C-t f
wait_for_pane "$OUTER" SWITCHED 50
reached="$(expand_at "$SESS" '#{pane_id}')"
[ "$reached" = "$picked" ] || die "switcher: picked $picked, reached $reached after renumbering"
[ "$(expand_at "$picked" '#{window_index}')" = 2 ] || die "switcher: the picked window was not renumbered"
grep -q 'capture-pane .* -t {-1}' "$TMUX_TMPDIR/fzf-args" || die "switcher preview must use the trailing pane ID"
echo "== the switcher follows the picked pane across renumbering =="

# 8) The waiting pane itself is now in window 2. Its number gets reused again.
tmux -L "$SOCK" select-window -t "$PANE1"
tmux -L "$OUTER" send-keys C-t f
wait_for_pane "$OUTER" 'Selected pane no longer exists' 50
[ "$(expand_at "$SESS" '#{pane_id}')" = "$PANE1" ] || die "switcher moved after the picked pane closed"
echo "== a closed pane leaves the client in place with a message =="

# 8b) The other pane of the same window. The list holds neither the pane the
# switcher was opened from nor, on a tmux where a popup is a pane, the popup.
cat >"$TMUX_TMPDIR/fzf" <<'EOF'
#!/bin/sh
cat >"$TMUX_TMPDIR/fzf-rows"
tmux list-panes -a -f '#{pane_modal_flag}' -F '#{window-style}' >"$TMUX_TMPDIR/popup-style"
grep " $(cat "$TMUX_TMPDIR/want")\$" "$TMUX_TMPDIR/fzf-rows"
EOF
beside="$(tmux -L "$SOCK" split-window -d -t "$PANE1" -P -F '#{pane_id}' 'echo SWITCHED; sleep 60')"
echo "$beside" >"$TMUX_TMPDIR/want"
tmux -L "$OUTER" send-keys C-t f
i=0
until [ "$(expand_at "$SESS" '#{pane_id}')" = "$beside" ]; do
  i=$((i + 1)); [ "$i" -lt 50 ] || die "switcher: did not reach the other pane of the same window"
  sleep 0.1
done
others="$(tmux -L "$SOCK" list-panes -a -F '#{pane_id}' | grep -vx "$PANE1" | sort)"
listed="$(awk '{ print $NF }' "$TMUX_TMPDIR/fzf-rows" | sort)"
[ "$listed" = "$others" ] || die "switcher: expected every pane but $PANE1, listed: $(echo "$listed" | tr '\n' ' ')"
if [ "$(opt @tmux_3_9)" = 1 ]; then
  [ "$(cat "$TMUX_TMPDIR/popup-style")" = "bg=#073642,fg=#839496" ] ||
    die "the popup lost its Solarized colors: '$(cat "$TMUX_TMPDIR/popup-style")'"
fi
tmux -L "$SOCK" kill-pane -t "$beside"
echo "== the switcher reaches a pane in the same window, and lists only the others =="

# 9) Reloading .tmux.conf twice more (3 loads total) must not duplicate the
#    agent-status resync hooks or clear hooks other plugins added, and a split
#    must recolor the window as often as after the first load.
reload_conf() {
  local rc=0 out
  out="$(tmux -L "$SOCK" source-file "$CONF" 2>&1)" || rc=$?
  disable_continuum_restore "$SOCK"
  [ -z "$out" ] || die "reload produced config errors: $out"
  if [ "$rc" -ne 0 ] && { [ -x "$HOME/.tmux/plugins/tpm/tpm" ] || [ "$rc" -ne 127 ]; }; then
    die "reload: source-file $CONF failed (exit $rc)"
  fi
}

SPLIT_WIN="$(tmux -L "$SOCK" new-window -dP -F '#{window_id}' -t "$SESS")"
REAL_TMUX="$(command -v tmux)"
RECOLOR_LOG="$TMUX_TMPDIR/recolor.log"
mkdir -p "$TMUX_TMPDIR/wrap"
cat >"$TMUX_TMPDIR/wrap/tmux" <<EOF
#!/bin/sh
if [ "\${1:-}" = "set-option" ]; then
  for a in "\$@"; do
    if [ "\$a" = "@agent_color" ]; then
      printf '%s\n' "\$*" >>"$RECOLOR_LOG"
      break
    fi
  done
fi
exec "$REAL_TMUX" "\$@"
EOF
chmod +x "$TMUX_TMPDIR/wrap/tmux"
tmux -L "$SOCK" set-environment -t "$SESS" PATH "$TMUX_TMPDIR/wrap:$PATH"

count_split_recolors() {
  local prev=0 cur=0 stable=0 i=0
  : >"$RECOLOR_LOG"
  tmux -L "$SOCK" split-window -d -t "$SPLIT_WIN"
  while [ "$i" -lt 30 ]; do
    cur="$(wc -l <"$RECOLOR_LOG" | tr -d ' ')"
    if [ "$cur" -gt 0 ] && [ "$cur" -eq "$prev" ]; then
      stable=$((stable + 1))
      [ "$stable" -ge 3 ] && break
    else
      stable=0
    fi
    prev="$cur"
    i=$((i + 1))
    sleep 0.1
  done
  printf '%s\n' "$cur"
}

recolors_first="$(count_split_recolors)"
[ "$recolors_first" -ge 1 ] || die "reload: split after first load did not recolor the window"

# Simulate hooks added by third-party plugins before reloading twice.
tmux -L "$SOCK" set-hook -ga window-layout-changed 'set -s @plugin_layout_changed 1'
tmux -L "$SOCK" set-hook -ga window-linked 'set -s @plugin_window_linked 1'

reload_conf
reload_conf

hooks_gw="$(tmux -L "$SOCK" show-hooks -gw)"
hooks_g="$(tmux -L "$SOCK" show-hooks -g)"
assert_hook_once() { # <hooks-text> <hook-name> <pattern> <label>
  local n
  n="$(printf '%s\n' "$1" | grep -E "^${2}\[[0-9]+\] " | grep -cE "$3" || true)"
  [ "$n" -eq 1 ] || die "reload: $4 expected 1 entry on $2, found ${n:-0}"
}

assert_hook_once "$hooks_gw" window-layout-changed '@agent_color' "agent window-layout-changed"
assert_hook_once "$hooks_g" window-linked '@agent_color' "agent window-linked"
assert_hook_once "$hooks_gw" window-layout-changed '@plugin_layout_changed' "plugin window-layout-changed"
assert_hook_once "$hooks_g" window-linked '@plugin_window_linked' "plugin window-linked"

recolors_third="$(count_split_recolors)"
[ "$recolors_third" -eq "$recolors_first" ] \
  || die "reload: split recolored $recolors_third times after 3 loads (expected $recolors_first)"
echo "== after 3 loads agent-status hooks stay single ($recolors_third recolor per split) and plugin hooks stay =="

echo "PASS"
