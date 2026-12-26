#!/bin/sh
# Names the quick key at the moment the slow way was taken, so a binding that
# arrived with an automatic pull gets noticed by whoever would gain from it.
#
# Usage: tmux_tip.sh CLIENT SLOW [NAME...]
#   CLIENT  the tmux client to show the line on
#   SLOW    the @uses name of what was just done
#   NAME... the uses not in the count file yet (tmux passes #{@uses})
# To announce a new binding, add a row to tips(); a slow way with no row yet
# also needs `run-shell -b '$HOME/bin/tmux_tip.sh ...'` in its binding.
# Showing a tip is itself counted, as "tip-<quick name>", in the counts
# bin/tmux_usage_flush.sh keeps: the weekly look can then tell a tip that
# taught the key from one that was ignored.
# ⚠️ Runs from a key binding: never fails.
set -u
[ "$#" -ge 2 ] || exit 0
client=$1
slow=$2
shift 2

# <slow name>|<quick name>|<line shown>, the first row still to be learned wins.
tips() {
  cat <<'ROWS'
yank|copy-output|prefix + Y で、直前のコマンドの出力を丸ごとコピーできます
yank|extrakto|prefix + y で、画面の単語・パス・URL を選んでコピーできます
wheel-scroll|output-top|prefix + u で、直前のコマンドの出力の先頭まで一気に戻れます
ROWS
}

# Three days of being told and still not using it is an answer, not an oversight.
max_days=3
file=${TMUX_USAGE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/tmux-usage}/usage.tsv
today=$(date +%F)

# Prints the row's "<quick name>|<line>" when one is due.
due=$(
  {
    tips | sed 's/^/tip|/'
    for name in "$@"; do printf 'use|%s|%s\n' "$today" "$name"; done
    [ -f "$file" ] && awk -F '\t' 'NF == 3 { print "use|" $1 "|" $2 }' "$file"
  } | awk -F '|' -v slow="$slow" -v today="$today" -v max="$max_days" '
    $1 == "tip" && $2 == slow { quick[++n] = $3; line[n] = $4 }
    $1 == "use" { used[$3] = 1; if (!seen[$3, $2]++) days[$3]++ }
    END {
      # One tip a day for each slow way: a burst of copies is one occasion.
      for (i = 1; i <= n; i++) if (seen["tip-" quick[i], today]) exit
      for (i = 1; i <= n; i++) {
        if (used[quick[i]] || days["tip-" quick[i]] >= max) continue
        print quick[i] "|" line[i]
        exit
      }
    }'
)
[ -n "$due" ] || exit 0
tmux set-option -sa @uses " tip-${due%%|*}" \; display-message -c "$client" "💡 ${due#*|}" 2>/dev/null
exit 0
