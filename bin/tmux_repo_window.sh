#!/bin/sh
# prefix + G: pick a repo in a popup and go to its pane — the first pane in
# this session inside the repo, or else a new shell window there.
# Works from any pane, including one where Claude Code holds the prompt.
set -eu

dir=$("$(dirname "$0")/ghq_pick.sh") || exit 0

# Capture before awk: in POSIX sh there is no pipefail, so piping list-panes
# directly would hide its failure and fall through to opening a new window.
# The filter drops this popup, which tmux 3.9 lists as a pane.
panes=$(tmux list-panes -s -f '#{!=:#{pane_modal_flag},1}' -F '#{window_id} #{pane_id} #{pane_current_path}')

target=$(printf '%s\n' "$panes" |
	DIR="$dir" awk '
		BEGIN { d = ENVIRON["DIR"] }
		{
			win = $1
			pane = $2
			if (!sub(/^[^ ]+ [^ ]+ /, "")) next
			if ($0 == d || index($0, d "/") == 1) {
				print win, pane
				exit
			}
		}
	')

if [ -n "$target" ]; then
	win=${target%% *}
	pane=${target#* }
	# Select the pane before the window so after-select-window does not stamp
	# @mru on the window's previously active sibling pane. Close the popup before
	# both: on tmux 3.9 it keeps the focus in its window while open.
	tmux display-popup -C \; select-pane -t "$pane" \; select-window -t "$win"
else
	tmux new-window -c "$dir"
fi
