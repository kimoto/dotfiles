#!/bin/bash

# How many times was each command typed lately, on this machine?
#
# Reads the usage log the .zshrc preexec hook keeps (one command per line:
# its name, and for some tools the subcommand and option names; one file per
# local day) and counts it. The log holds no values, so this output does not
# either: it is safe to hand to a scout as it is, but it still
# shows every tool a machine uses, so it goes to private places only.
# The log is kept only where DOTFILES_USAGE_LOG=1; elsewhere this says so, so
# an empty count is not read as "nothing was used".
#
# Usage: usage_counts.sh [--days N | --all] [--names | --wait]
#   --days N  the last N days, today included (default 7)
#   --all     everything logged
#   --names   count by command name alone (`git log` and `git push` as `git`)
#   --wait    rank by the seconds a person waited instead, from the wait log
#             the same hook keeps: what to speed up first
# Output: a line saying which days were read, then <count>\t<command>, most
# used first, ties by command. With --wait, <total seconds>\t<count>\t<command
# line>, most waited first: one line per command line, its commands joined by
# " | ", since a pipeline or a chain is waited on as one.
#
# Env: XDG_STATE_HOME (the log is $XDG_STATE_HOME/dotfiles/usage, as in
# .zshrc); USAGE_LOG_DIR overrides the whole path (tests);
# USAGE_COUNTS_TODAY (YYYY-MM-DD, tests).

set -euo pipefail

LOG_DIR="${USAGE_LOG_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/usage}"

USAGE="usage: usage_counts.sh [--days N | --all] [--names | --wait]"
days=7
names_only=0
wait=0
window=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --all | --days)
            [ -z "$window" ] || { echo "$USAGE" >&2; exit 2; }
            window=$1
            ;;
    esac
    case "$1" in
        --all) days=0 ;;
        --days)
            days="${2:-}"
            if ! [[ "$days" =~ ^[1-9][0-9]*$ ]]; then
                echo "usage_counts: --days takes a whole number of days, 1 or more" >&2
                exit 2
            fi
            shift
            ;;
        --names) names_only=1 ;;
        --wait) wait=1 ;;
        *) echo "$USAGE" >&2; exit 2 ;;
    esac
    shift
done

if [ "${DOTFILES_USAGE_LOG:-}" != 1 ]; then
    echo "usage_counts: the usage log is off here (DOTFILES_USAGE_LOG is not 1)" >&2
fi

if [ ! -d "$LOG_DIR" ]; then
    echo "usage_counts: no usage log yet: $LOG_DIR" >&2
    exit 1
fi

# Days are picked by file name, not mtime: a file name is the day it holds,
# whatever a backup or a copy did to its timestamps. macOS date has no -d, so
# the first day is worked out with whichever form this date understands.
first=""
if [ "$days" -gt 0 ]; then
    today="${USAGE_COUNTS_TODAY:-$(date +%Y-%m-%d)}"
    back=$((days - 1))
    first=$(date -d "$today -$back days" +%Y-%m-%d 2>/dev/null ||
        date -j -v-"$back"d -f %Y-%m-%d "$today" +%Y-%m-%d)
fi

if [ "$names_only" -eq 1 ] && [ "$wait" -eq 1 ]; then
    echo "$USAGE" >&2
    exit 2
fi
ext="log"
[ "$wait" -eq 0 ] || ext="wait"

files=()
for f in "$LOG_DIR"/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]."$ext"; do
    [ -e "$f" ] || continue
    day=$(basename "$f" .$ext)
    [[ -z "$first" || ! "$day" < "$first" ]] && files+=("$f")
done

if [ "${#files[@]}" -eq 0 ]; then
    echo "# no days logged${first:+ since $first}"
    exit 0
fi

echo "# $(basename "${files[0]}" .$ext) to $(basename "${files[${#files[@]} - 1]}" .$ext), ${#files[@]} days logged"
export LC_ALL=C
if [ "$wait" -eq 1 ]; then
    awk -F'\t' 'NF >= 2 && $1 ~ /^[0-9]+$/ { total[$2] += $1; n[$2]++ }
        END { for (c in total) printf "%d\t%d\t%s\n", total[c], n[c], c }' "${files[@]}" |
        sort -t"$(printf '\t')" -k1,1nr -k3
    exit 0
fi
if [ "$names_only" -eq 1 ]; then
    cat "${files[@]}" | cut -d' ' -f1
else
    cat "${files[@]}"
fi | sort | uniq -c | sort -k1,1nr -k2 |
    awk '{ n = $1; sub(/^ *[0-9]+ /, ""); printf "%d\t%s\n", n, $0 }'
