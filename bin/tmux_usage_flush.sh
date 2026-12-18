#!/bin/sh
# Adds the feature names .tmux.conf collected in @uses to a per-day count file,
# so a weekly look can see which tmux bindings are pressed and which are not.
#
# Usage: tmux_usage_flush.sh NAME...   (tmux passes the expanded #{@uses})
# Writes: one "<YYYY-MM-DD>\t<name>\t<count>" line per name to
#   $TMUX_USAGE_DIR (default $XDG_STATE_HOME/tmux-usage, else
#   ~/.local/state/tmux-usage)/usage.tsv
# A name that is not plain lowercase words is dropped: the file must only ever
# hold names, never text a pane or a command line could have put there.
# ⚠️ Runs from a tmux hook: never fails, prints nothing.
set -u
[ "$#" -gt 0 ] || exit 0
dir=${TMUX_USAGE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/tmux-usage}
mkdir -p "$dir" 2>/dev/null || exit 0
day=$(date +%F)
printf '%s\n' "$@" | grep -E '^[a-z][a-z0-9-]{0,39}$' | sort | uniq -c |
  awk -v d="$day" '{ printf "%s\t%s\t%s\n", d, $2, $1 }' >>"$dir/usage.tsv" 2>/dev/null
exit 0
