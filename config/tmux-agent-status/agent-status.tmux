#!/bin/sh
# tmux-agent-status: which panes hold a coding agent (Claude Code, Codex)
# waiting on you or finished, and a switcher that jumps there first.
# .tmux.conf loads this with run-shell, the way tpm loads a plugin; each
# agent's hooks call scripts/hook.sh. The theme's window-status formats read
# @agent_color, which this keeps in step with the panes.
#   @agent_status_switch_key  key for the switcher popup (default f)
set -eu

DIR="$(cd "$(dirname "$0")" && pwd)"

# Window color: red if any pane waits, else yellow if any is done (state.sh
# colors). Recomputed when panes move or die, deferred via run-shell -b, and
# the status formats read only the plain @agent_color: evaluating #{P:}
# mid-command or at draw time crashes tmux 3.7. Numbered slots replace
# themselves on reload without clearing hooks other plugins added.
waiting='#{m:*waiting*,#{P:#{@agent_state}}}'
done='#{m:*done*,#{P:#{@agent_state}}}'
tmux set-option -g @agent_win_color "#{?$waiting,#dc322f,#{?$done,#b58900,}}"
resync='run-shell -b "tmux set-option -wF -t \"#{window_id}\" @agent_color \"##{E:@agent_win_color}\""'
tmux set-hook -gw 'window-layout-changed[201]' "$resync" \; \
     set-hook -g 'window-linked[202]' "$resync"

# Hide the trailing pane ID in fzf but use it for both the preview and the
# jump. The binding notes the pane it was pressed in: from tmux 3.9 a popup is
# itself a pane, and asking inside it would name the popup.
key="$(tmux show-option -gqv @agent_status_switch_key)"
# Only $DIR expands now; the rest runs in the popup's shell.
# shellcheck disable=SC2016
{
  popup='"'"$DIR"'/scripts/switcher.sh" "$(tmux show-option -gqv @agent_switch_from)"'
  popup="$popup"' | fzf --reverse --prompt="switch> " --with-nth=..-2'
  popup="$popup"' --preview "tmux capture-pane -ep -t {-1}" --preview-window "right,60%"'
  popup="$popup"' | if read -r sel && [ -n "$sel" ]; then'
  # The popup closes in the same command as the jump: a tmux 3.9 popup keeps
  # the focus in its window while open, so a jump to a pane beside it is lost.
  popup="$popup"' if tmux has-session -t "${sel##* }" 2>/dev/null;'
  popup="$popup"' then tmux display-popup -C \; switch-client -t "${sel##* }";'
  popup="$popup"' else tmux display-message "Selected pane no longer exists"; fi; fi'
}
tmux bind-key -N "Switch to any pane, waiting agent first, then most recent" \
  "${key:-f}" set-option -gF @agent_switch_from "#{pane_id}" \\\; \
  display-popup -E -w 90% -h 70% "$popup"
