#!/bin/bash
# Wait for a pull request to settle, for a local Claude Code session that has
# no PR-activity subscription: an agent starts it in the background right after
# `gh pr create` (claude_pr_description_reminder.sh says so) and is woken when
# it exits. One line on stdout says what happened.
#
# Usage: watch_pr.sh [--until-merged] <pr number | url | branch>
#        (gh resolves the repo)
# By default it returns once every check has passed, because an agent that
# started it "to wait for CI" otherwise hears nothing until the merge; waiting
# for the merge as well is the explicit --until-merged.
# Exit:  0 merged, 1 a check failed, 2 usage, 3 closed unmerged,
#        4 GitHub kept failing, 5 every check passed (default mode only).
# A check that registers more than about 90 s after the others settle is
# still missed; --until-merged is the wait that cannot be fooled by it.
set -uo pipefail

usage() {
  echo "usage: watch_pr.sh [--until-merged] <pr number | url | branch>" >&2
  exit 2
}
until_merged=false
if [ "${1:-}" = --until-merged ]; then
  until_merged=true
  shift
fi
[ $# -eq 1 ] || usage
pr=$1

# A PR that just moved (a push, a check finishing) tends to move again soon,
# so it is polled every 30 s; each poll that sees nothing new doubles the wait,
# up to 1 min. A merge is then heard at most a minute late, and a PR left for
# hours of review costs 60 calls an hour, far under GitHub's 5000.
min_interval=30
max_interval=60
# While a check is still running, a failure is heard within 10 s. Not
# `gh pr checks --watch`: it waits for the checks only, so one that never
# finishes would hide a merge or close.
running_interval=10
# Ten failed polls in a row, by then minutes apart, is an outage or a PR that
# is gone, not a blip.
max_failures=10

# Identify a check the same way across failing, running and passed: kind
# (CheckRun vs StatusContext), workflow, and name. Two workflows can share a
# job name, and a check run can share a name with a legacy commit status.
# Within a check's runs, an uncompleted run (such as a queued re-run with no
# startedAt yet) outranks completed ones; otherwise the newest timestamp wins.
# The require-checklist status stays pending until the owner ticks a box in the
# PR body (.github/workflows/pr-checklist.yml), so it neither keeps the watch
# polling fast nor stops "checks passed".
jq_defs='
  def check_key:
    [
      (if (.__typename // "") != "" then .__typename
       elif (.context // "") != "" then "StatusContext"
       else "CheckRun" end),
      (.workflowName // ""),
      (.name // .context // "")
    ];
  def check_label:
    if (.workflowName // "") != "" then "\(.workflowName)/\(.name // .context)"
    else (.name // .context) end;
  def in_progress:
    (.status // "") != "" and .status != "COMPLETED";
  def latest:
    (.statusCheckRollup // [])
    | group_by(check_key)
    | map(max_by([
        (if in_progress then 1 else 0 end),
        (.startedAt // .createdAt // ""),
        (.completedAt // "")
      ]));
  def owner:
    (.context // "") == "require-checklist" and (.state // "") == "PENDING";
'

# A check run reports .conclusion, a legacy commit status .state. Only the
# newest run of each check counts, and CANCELLED is not a failure: every
# workflow here cancels in progress, so a push or a body edit leaves a
# cancelled run in the rollup, alone until its replacement registers.
failing="$jq_defs"'
  [latest[]
    | select((in_progress | not) and ((.conclusion // .state // "")
        | IN("FAILURE", "ERROR", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED")))
    | check_label] | join(", ")'
running="$jq_defs"'
  any(latest[]; (in_progress or (.state // "") == "PENDING") and (owner | not))'
# Passed means at least one check, and the newest run of every check concluded
# with something other than a failure or a cancel. A cancelled newest run is
# waiting for its replacement, so it is not a pass yet.
passed="$jq_defs"'
  latest | length > 0 and all(.[]; owner or ((in_progress | not) and ((.conclusion // .state // "")
      | IN("SUCCESS", "SKIPPED", "NEUTRAL"))))'
has_owner="$jq_defs"'any(latest[]; owner)'

wait_and_back_off() {
  sleep "$interval"
  interval=$((interval * 2))
  [ "$interval" -le "$max_interval" ] || interval=$max_interval
}

interval=$min_interval
previous=""
same=0
failures=0
while true; do
  if ! json=$(gh pr view "$pr" --json state,url,statusCheckRollup 2>/dev/null); then
    failures=$((failures + 1))
    if [ "$failures" -ge "$max_failures" ]; then
      echo "giving up: gh pr view $pr failed $failures times in a row"
      exit 4
    fi
    # A failed poll breaks any row of identical good polls; clearing previous
    # too makes the next good poll start a fresh row of three.
    previous=""
    same=0
    wait_and_back_off
    continue
  fi
  failures=0
  if [ "$json" != "$previous" ]; then
    interval=$min_interval
    previous=$json
    same=0
  else
    same=$((same + 1))
  fi
  url=$(jq -r '.url' <<<"$json")
  case $(jq -r '.state' <<<"$json") in
    MERGED) echo "merged: $url"; exit 0 ;;
    CLOSED) echo "closed without merging: $url"; exit 3 ;;
  esac
  failed=$(jq -r "$failing" <<<"$json")
  if [ -n "$failed" ]; then
    echo "check failed ($failed): $url"
    exit 1
  fi
  # Three identical polls in a row (about 90 s with the back-off), not one: a
  # check that registers after the others, such as a workflow_run chained on
  # them, would otherwise be missed and the PR called green early. A check
  # still queued or running is never green, even when an older run of it
  # passed.
  if ! $until_merged && [ "$same" -ge 2 ] && ! jq -e "$running" <<<"$json" >/dev/null \
    && jq -e "$passed" <<<"$json" >/dev/null; then
    if jq -e "$has_owner" <<<"$json" >/dev/null; then
      echo "checks passed, waiting for the owner to tick a box in the PR body: $url"
    else
      echo "checks passed: $url"
    fi
    exit 5
  fi
  if jq -e "$running" <<<"$json" >/dev/null; then
    sleep "$running_interval"
  else
    wait_and_back_off
  fi
done
