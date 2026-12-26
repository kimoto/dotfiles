#!/bin/sh
# Which counted features of a tool were used over the last days, and which were
# never used: the input for deciding what to improve, move or drop.
#
# Usage: usage_tsv_report.sh TOOL [--days N] [--conf FILE]
#   TOOL         tmux: bindings tagged `@uses " name"` in .tmux.conf
#                zsh:  this repo's aliases and functions (usage_report.sh
#                      --defined) and its bin/ scripts
#                nvim, hammerspoon: the `names` file their counter
#                      (hammerspoon/usage_tsv.lua) keeps beside the counts
#   --days N     window, counting today (default 7)
#   --conf FILE  where the counted names are read from: the tmux config
#                (default ~/.tmux.conf), for zsh a bin/ directory
#                (default this repo's), else a names file (default the one
#                beside the counts)
# Reads $XDG_STATE_HOME/<TOOL>-usage/usage.tsv (default state dir
# ~/.local/state; USAGE_TSV_DIR overrides the directory, for tests): the
# "<YYYY-MM-DD>\t<name>\t<count>" lines bin/tmux_usage_flush.sh, the .zshrc
# usage hook and hammerspoon/usage_tsv.lua append.
# Output: "<count>\t<name>" most used first, then "0\t<name>" for each counted
# name with no use in the window. No file yet exits 1 with a message, so
# "nothing recorded" is never read as "nothing used". No names to read exits 1
# too, or a table without its "0" rows would read as "everything is used".
set -eu
export LC_ALL=C
usage="usage: usage_tsv_report.sh tmux|zsh|nvim|hammerspoon [--days N] [--conf FILE]"
base_dir=$(cd "$(dirname "$0")/.." && pwd)
tool=${1:-}
case $tool in tmux | zsh | nvim | hammerspoon) shift ;; *) echo "$usage" >&2; exit 2 ;; esac
days=7
conf=
while [ "$#" -gt 0 ]; do
  case $1 in --days | --conf) [ "$#" -ge 2 ] || { echo "$usage" >&2; exit 2; } ;; esac
  case $1 in
    --days) days=$2; shift 2 ;;
    --conf) conf=$2; shift 2 ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
case $days in '' | *[!0-9]* | 0) echo "usage_tsv_report.sh: --days takes a number, 1 or more" >&2; exit 2 ;; esac
env_dir=
[ "$tool" = tmux ] && env_dir=${TMUX_USAGE_DIR:-}
dir=${USAGE_TSV_DIR:-${env_dir:-${XDG_STATE_HOME:-$HOME/.local/state}/$tool-usage}}
file=$dir/usage.tsv
[ -f "$file" ] || { echo "usage_tsv_report.sh: no counts yet ($file)" >&2; exit 1; }

case $tool in
  tmux) names_from=${conf:-$HOME/.tmux.conf} ;;
  zsh) names_from=${conf:-$base_dir/bin} ;;
  *) names_from=${conf:-$dir/names} ;;
esac

# Read apart from the names below, so that a failure here is not blamed on them.
defined=
if [ "$tool" = zsh ]; then
  defined=$("$base_dir/bin/usage_report.sh" --defined) ||
    { echo "usage_tsv_report.sh: usage_report.sh --defined failed, so no aliases or functions" >&2; exit 1; }
fi

# The names a use could have been counted under, one per line.
counted() {
  case $tool in
    tmux)
      grep -oE '@uses " [a-z][a-z0-9-]*"' "$names_from" 2>/dev/null | sed 's/^@uses " //; s/"$//'
      ;;
    zsh)
      scripts=$(for f in "$names_from"/*; do
        if [ -f "$f" ] && [ -x "$f" ]; then basename "$f"; fi
      done)
      # The config's names alone would hide that no script was listed.
      [ -n "$scripts" ] || return 1
      printf '%s\n' "$defined" | cut -f2
      printf '%s\n' "$scripts"
      ;;
    *) cat "$names_from" 2>/dev/null ;;
  esac
}
names=$(counted || true)
[ -n "$names" ] || { echo "usage_tsv_report.sh: no counted names in $names_from" >&2; exit 1; }

# The oldest day kept, as YYYY-MM-DD; BSD date (macOS) and GNU date spell it differently.
since=$(date -v-"$((days - 1))"d +%F 2>/dev/null || date -d "-$((days - 1)) days" +%F)
printf '%s\n' "$names" | sort -u | awk -F '\t' -v since="$since" '
  # A line a failed write cut short is skipped, not read as a name.
  FILENAME != "-" { if (NF == 3 && $3 ~ /^[0-9]+$/ && $1 >= since) n[$2] += $3; next }
  !($1 in n) { zero[++z] = $1 }
  END {
    for (k in n) printf "%d\t%s\n", n[k], k | "sort -k1,1nr -k2,2"
    close("sort -k1,1nr -k2,2")
    for (i = 1; i <= z; i++) printf "0\t%s\n", zero[i]
  }
' "$file" -
