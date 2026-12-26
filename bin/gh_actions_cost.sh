#!/bin/bash

# GitHub Actions minutes for private repos: will this month fit the plan?
#
#   gh_actions_cost.sh forecast [OWNER]        month-end projection; exit 1 = warn
#   gh_actions_cost.sh breakdown OWNER/REPO [SINCE]
#                                              billed vs actual per workflow/job
#   gh_actions_cost.sh merge OWNER/REPO [SINCE]
#                                              billed minutes saved by merging jobs
#
# Public repos are free, so only private ones count. Private-repo jobs are
# billed per job, each rounded UP to a whole minute: a 5-second job costs 1
# minute, and six 30-second jobs cost 6 where one 3-minute job costs 3.
# `breakdown` shows that rounding as "waste", which is where the minutes go.
#
# The projection is minutes used so far + the last week's daily pace x days left.
#
# Why forecast exists: GitHub mails at 90% and 100% of included minutes, but
# by 90% the month is already lost (Sep 2026: 90% on the 22nd). A linear
# projection from full days so far says the same thing much earlier.
#
# Tests feed data through GH_ACTIONS_COST_USAGE_JSON / _REPOS_JSON /
# _JOBS_JSON (files) and GH_ACTIONS_COST_TODAY (YYYY-MM-DD) instead of the API.

set -euo pipefail

# Pro plan. Change here if the plan changes, never per call: a threshold
# passed on the command line is a threshold every caller picks differently.
INCLUDED_MINUTES=3000
# Warn only when the projection says the plan will be paid for. A normal month
# sits near 90%, so a lower bar warns nearly every day, and a warning that is
# always on goes unread like the mails did. At 100 it still fired on Sep 7.
WARN_PERCENT=100
# Included minutes are counted in Linux-minute equivalents; grossAmount at the
# Linux rate converts other runners (Windows 2x, macOS 10x) the same way.
LINUX_RATE=0.006
# The month-end projection runs on the last week's pace, not the month's average:
# a pace that had dropped kept warning for days when averaged from the 1st. 7 days spans every weekday once.
RECENT_DAYS=7

usage() {
    sed -n '3,6p' "$0" | sed 's/^# \{0,1\}//' >&2
    exit 2
}

die() {
    echo "gh_actions_cost: $*" >&2
    exit 2
}

today() { echo "${GH_ACTIONS_COST_TODAY:-$(date -u +%Y-%m-%d)}"; }

fetch_usage() { # $1 owner, $2 YYYY-MM-DD
    if [ -n "${GH_ACTIONS_COST_USAGE_JSON:-}" ]; then
        cat "$GH_ACTIONS_COST_USAGE_JSON"
        return
    fi
    local y m
    y=${2%%-*}
    m=$((10#$(echo "$2" | cut -d- -f2)))
    gh api "/users/$1/settings/billing/usage?year=$y&month=$m"
}

fetch_repos() { # $1 owner
    if [ -n "${GH_ACTIONS_COST_REPOS_JSON:-}" ]; then
        cat "$GH_ACTIONS_COST_REPOS_JSON"
        return
    fi
    gh repo list "$1" --limit 1000 --json name,isPrivate
}

forecast() {
    local owner=${1:-$(gh api user --jq .login)} day usage repos out
    day=$(today)
    # Any failure exits 2, never 1: 1 means WARN, and a broken check that
    # reads as a warning gets ignored the same way a quiet one does.
    usage=$(fetch_usage "$owner" "$day") || die "could not read billing usage"
    repos=$(fetch_repos "$owner") || die "could not list repos"
    out=$(jq -rn \
        --argjson usage "$usage" --argjson repos "$repos" --arg today "$day" \
        --argjson included "$INCLUDED_MINUTES" --argjson warn "$WARN_PERCENT" \
        --argjson rate "$LINUX_RATE" --argjson window "$RECENT_DAYS" '
        ([$repos[] | select(.isPrivate) | .name]) as $private
        | ($today | strptime("%Y-%m-%d")) as $t
        | ($t[2]) as $dom
        | ([$t[0], $t[1] + 1, 0, 0, 0, 0, 0, 0] | mktime | gmtime | .[2]) as $days_in_month
        | [$usage.usageItems[]
            | select(.product == "actions" and .unitType == "Minutes")
            | select(.repositoryName as $r | $private | index($r))
            | {repo: .repositoryName, day: .date[0:10], min: (.grossAmount / $rate)}] as $items
        | ([$items[].min] | add // 0) as $used
        | ($dom - 1) as $full_days
        | if $full_days < 1 then
            "used \($used | floor) of \($included) private minutes; too early in the month to project\nstatus: ok"
          else
            ([$items[] | select(.day < $today) | .min] | add // 0) as $done
            | ($done / $full_days) as $avg_day
            | ([$window, $full_days] | min) as $win
            | ($dom - $win) as $from
            | def recent: [.[] | select(.day < $today and (.day[8:10] | tonumber) >= $from) | .min] | add // 0;
              ($items | recent / $win) as $per_day
            | ($days_in_month - $full_days) as $left
            | ($done + $per_day * $left) as $proj
            | ($proj * 100 / $included) as $pct
            | [
                "used \($used | floor) of \($included) private minutes"
                    + " (full days: \($full_days), month avg \($avg_day | floor)/day,"
                    + " last \($win) days \($per_day | floor)/day)",
                "projected month-end: \($proj | floor) (\($pct | floor)% of included)",
                (if $proj > $included then
                    (if $per_day > 0 then $full_days + (($included - $done) / $per_day) else $full_days end
                        | ceil) as $out_day
                    | "projected to run out on day \($out_day) of \($days_in_month)"
                 else empty end),
                "top repos (projected):",
                ($items | map(select(.day < $today)) | group_by(.repo)
                    | map(. as $r | {repo: $r[0].repo, p: (([$r[].min] | add) + ($r | recent / $win) * $left)})
                    | sort_by(-.p) | .[:5][] | "  \(.p | floor)\t\(.repo)"),
                "status: \(if $pct >= $warn then "WARN" else "ok" end)"
              ] | join("\n")
          end') || die "could not compute the forecast"
    # A token that cannot see private repos gets a list without them, not an
    # error, and zero counted minutes would read as "ok".
    jq -e 'any(.[]; .isPrivate)' <<<"$repos" >/dev/null ||
        die "no private repos visible, so nothing could be measured"
    echo "$out"
    case "$out" in *"status: WARN"*) return 1 ;; esac
}

# next_day YYYY-MM-DD: GNU date first, then BSD (macOS), as usage_counts.sh does.
next_day() {
    date -u -d "$1 + 1 day" +%Y-%m-%d 2>/dev/null ||
        date -u -j -v+1d -f %Y-%m-%d "$1" +%Y-%m-%d
}

# The runs search silently stops at 1,000 per query, so ask one day at a
# time, and stop on a day that still has more.
fetch_run_ids() { # $1 owner/repo, $2 since → run ids, one per line
    local day=$2 end page out total got
    end=$(today)
    while [ ! "$day" \> "$end" ]; do
        page=1 got=0 total=0
        while :; do
            out=$(gh api "/repos/$1/actions/runs?created=$day&per_page=100&page=$page" \
                --jq '.total_count, .workflow_runs[].id') || die "could not list runs for $day"
            total=$(head -n 1 <<<"$out")
            out=$(tail -n +2 <<<"$out")
            [ -n "$out" ] || break
            echo "$out"
            got=$((got + $(wc -l <<<"$out")))
            [ "$got" -lt "$total" ] || break
            page=$((page + 1))
        done
        [ "$got" -ge "$total" ] || die "$day has $total runs, over the 1,000 a query returns; cannot count it"
        day=$(next_day "$day")
    done
}

# Each run costs one call against the 5,000/hour limit the whole account
# shares. Refuse up front instead of emptying it halfway.
check_api_budget() { # $1 owner/repo, $2 since
    local runs remaining days=0 day=$2 end calls
    end=$(today)
    while [ ! "$day" \> "$end" ]; do days=$((days + 1)); day=$(next_day "$day"); done
    runs=${GH_ACTIONS_COST_RUN_COUNT:-$(gh api "/repos/$1/actions/runs?created=>=$2&per_page=1" \
        --jq .total_count)} || die "could not count runs"
    remaining=${GH_ACTIONS_COST_RATE_REMAINING:-$(gh api rate_limit --jq .resources.core.remaining)} ||
        die "could not read the API rate limit"
    case "$runs$remaining" in "" | *[!0-9]*) die "unreadable run count or rate limit" ;; esac
    # One jobs call per run, one list call per day and per extra page of 100.
    calls=$((runs + days + runs / 100))
    # Half the remaining calls: the rest stays for whatever else runs this hour.
    if [ $((calls * 2)) -gt "$remaining" ]; then
        die "$runs runs need ~$calls API calls; only $remaining left this hour. Pick a later SINCE or wait."
    fi
}

# One API call per run, 8 at a time, after one list call per day. The
# wait is the fetch itself; billing usage has no per-job breakdown to use instead.
fetch_jobs() { # $1 owner/repo, $2 since → [{run_id, workflow, job, started_at, completed_at}]
    if [ -n "${GH_ACTIONS_COST_JOBS_JSON:-}" ]; then
        cat "$GH_ACTIONS_COST_JOBS_JSON"
        return
    fi
    fetch_run_ids "$1" "$2" \
        | xargs -P 8 -I{} gh api "/repos/$1/actions/runs/{}/jobs?per_page=100" \
            --jq '.jobs[] | select(.started_at and .completed_at)
                  | {run_id: .run_id, workflow: .workflow_name, job: .name,
                     conclusion, started_at, completed_at}' \
        | jq -s .
}

merge_jobs() {
    [ $# -ge 1 ] || usage
    local since=${2:-$(today | cut -c1-8)01} jobs
    [[ "$since" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || die "SINCE must be YYYY-MM-DD, got $since"
    if [ -z "${GH_ACTIONS_COST_JOBS_JSON:-}" ]; then
        check_api_budget "$1" "$since"
    fi
    jobs=$(fetch_jobs "$1" "$since") || die "could not fetch jobs"
    jq -e 'type == "array" and all(.[]; has("run_id") and .run_id != null)' <<<"$jobs" >/dev/null ||
        die "job input must include run_id for every job"
    # On stdin, not --argjson: a month of jobs passes the 128 KiB cap on one argument.
    jq -r '. as $all
        | [$all[].workflow] | unique as $workflows
        | [$workflows[] as $workflow
            | ([$all[] | select(.workflow == $workflow) | .run_id] | unique | length) as $runs
            | ([$all[] | select(.workflow == $workflow and .conclusion != "skipped")
                | {run_id, s: ((.completed_at | fromdate) - (.started_at | fromdate))}]
                | group_by(.run_id)
                | map({seconds: ([.[].s] | add),
                       billed: ([.[].s | ([1, ((. + 59) / 60 | floor)] | max)] | add)})) as $groups
            | ([ $groups[].billed ] | add // 0) as $now
            | ([ $groups[].seconds | ([1, ((. + 59) / 60 | floor)] | max) ] | add // 0) as $merged
            | {workflow: $workflow, runs: $runs, now: $now,
               merged: $merged, saved: ($now - $merged)}]
        | sort_by(-.saved)
        | ( ["runs", "billed now", "merged", "saved", "workflow"] | @tsv),
          (.[] | [.runs, .now, .merged, .saved, .workflow] | @tsv)' <<<"$jobs"
}

breakdown() {
    [ $# -ge 1 ] || usage
    local since=${2:-$(today | cut -c1-8)01}
    [[ "$since" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || die "SINCE must be YYYY-MM-DD, got $since"
    if [ -z "${GH_ACTIONS_COST_JOBS_JSON:-}" ]; then
        check_api_budget "$1" "$since"
    fi
    # A skipped job gets timestamps but no runner, so it is not billed.
    fetch_jobs "$1" "$since" | jq -r '
        map(select(.conclusion != "skipped"))
        | map(((.completed_at | fromdate) - (.started_at | fromdate)) as $s
            | {key: "\(.workflow) / \(.job)", s: $s,
               billed: ([1, (($s + 59) / 60 | floor)] | max)})
        | group_by(.key)
        | map({key: .[0].key, n: length, s: ([.[].s] | add), billed: ([.[].billed] | add)})
        | sort_by(-.billed)
        | (["billed", "actual", "waste", "jobs", "workflow / job"] | @tsv),
          (.[] | [.billed, (.s / 60 | floor),
                  "\(100 - (.s * 100 / (.billed * 60)) | floor)%", .n, .key] | @tsv)'
}

case "${1:-}" in
    forecast) shift; forecast "$@" ;;
    breakdown) shift; breakdown "$@" ;;
    merge) shift; merge_jobs "$@" ;;
    *) usage ;;
esac
