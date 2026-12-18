#!/bin/sh
# Which tmux features were used over the last days, and which counted ones
# were never used: the input for deciding what to improve, move or drop.
#
# Usage: tmux_usage_report.sh [--days N] [--conf FILE]
#   --days N     window, counting today (default 7)
#   --conf FILE  the tmux config whose `@uses " name"` tags list every counted
#                feature (default ~/.tmux.conf)
# Reads the file bin/tmux_usage_flush.sh writes ($TMUX_USAGE_DIR/usage.tsv).
# Output: "<count>\t<name>" most used first, then "0\t<name>" for each tagged
# feature with no use in the window. No file yet exits 1 with a message, so
# "nothing recorded" is never read as "nothing used".
set -eu
days=7
conf=$HOME/.tmux.conf
while [ "$#" -gt 0 ]; do
  case $1 in
    --days) days=$2; shift 2 ;;
    --conf) conf=$2; shift 2 ;;
    *) echo "usage: tmux_usage_report.sh [--days N] [--conf FILE]" >&2; exit 2 ;;
  esac
done
case $days in '' | *[!0-9]*) echo "tmux_usage_report.sh: --days takes a number" >&2; exit 2 ;; esac
file=${TMUX_USAGE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/tmux-usage}/usage.tsv
[ -f "$file" ] || { echo "tmux_usage_report.sh: no counts yet ($file)" >&2; exit 1; }

# The oldest day kept, as YYYY-MM-DD; BSD date (macOS) and GNU date spell it differently.
since=$(date -v-"$((days - 1))"d +%F 2>/dev/null || date -d "-$((days - 1)) days" +%F)
tagged=$(grep -oE '@uses " [a-z][a-z0-9-]*"' "$conf" 2>/dev/null | sed 's/^@uses " //; s/"$//' | sort -u || true)

tmp=$(mktemp "${TMPDIR:-/tmp}/tmux_usage.XXXXXX")
trap 'rm -f "$tmp"' EXIT
awk -F '\t' -v since="$since" '$1 >= since { n[$2] += $3 } END { for (k in n) printf "%d\t%s\n", n[k], k }' "$file" |
  sort -k1,1nr -k2,2 >"$tmp"
cat "$tmp"
for name in $tagged; do
  cut -f2 "$tmp" | grep -qxF "$name" || printf '0\t%s\n' "$name"
done
