#!/usr/bin/env bats

# Tests for bin/gh_actions_cost.sh. What they pin down is the verdict: a
# forecast that under-counts reads as "ok" all month and the bill arrives
# anyway, and one that counts public repos warns about minutes that are free.
# Repo names and numbers here are made up; real usage never goes in this repo.

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
    SCRIPT="$REPO_ROOT/bin/gh_actions_cost.sh"
    TMP="$(mktemp -d)"
    export GH_ACTIONS_COST_USAGE_JSON="$TMP/usage.json"
    export GH_ACTIONS_COST_REPOS_JSON="$TMP/repos.json"
    export GH_ACTIONS_COST_JOBS_JSON="$TMP/jobs.json"
    cat >"$GH_ACTIONS_COST_REPOS_JSON" <<'EOF'
[{"name":"secret-app","isPrivate":true},{"name":"open-lib","isPrivate":false}]
EOF
}

teardown() {
    rm -rf "$TMP"
}

# usage_items REPO:DAY:MINUTES ... — Linux minutes at the Linux rate.
usage_items() {
    local items=() r d m
    for spec in "$@"; do
        IFS=: read -r r d m <<<"$spec"
        items+=("$(jq -cn --arg r "$r" --arg d "2030-04-${d}T00:00:00Z" --argjson m "$m" \
            '{date: $d, product: "actions", sku: "Actions Linux", unitType: "Minutes",
              quantity: $m, grossAmount: ($m * 0.006), repositoryName: $r}')")
    done
    local IFS=,
    echo "{\"usageItems\":[${items[*]}]}" >"$GH_ACTIONS_COST_USAGE_JSON"
}

@test "forecast: a pace that ends the month under the plan is ok" {
    usage_items secret-app:01:50 secret-app:02:50
    GH_ACTIONS_COST_TODAY=2030-04-03 run "$SCRIPT" forecast someone
    [ "$status" -eq 0 ]
    [[ "$output" == *"projected month-end: 1500 (50% of included)"* ]]
    [[ "$output" == *"status: ok"* ]]
}

@test "forecast: a pace just under the plan stays quiet" {
    # 90% is a normal month here; warning on it would warn every day.
    usage_items secret-app:01:90 secret-app:02:90
    GH_ACTIONS_COST_TODAY=2030-04-03 run "$SCRIPT" forecast someone
    [ "$status" -eq 0 ]
    [[ "$output" == *"(90% of included)"* ]]
}

@test "forecast: a pace that runs out warns with exit 1 and names the day" {
    usage_items secret-app:01:150 secret-app:02:150
    GH_ACTIONS_COST_TODAY=2030-04-03 run "$SCRIPT" forecast someone
    [ "$status" -eq 1 ]
    [[ "$output" == *"projected month-end: 4500"* ]]
    [[ "$output" == *"run out on day 20 of 30"* ]]
    [[ "$output" == *"status: WARN"* ]]
}

@test "forecast: public repo minutes are free and never count" {
    usage_items secret-app:01:10 open-lib:01:5000 open-lib:02:5000
    GH_ACTIONS_COST_TODAY=2030-04-03 run "$SCRIPT" forecast someone
    [ "$status" -eq 0 ]
    [[ "$output" == *"used 10 of 3000"* ]]
    [[ "$output" != *"open-lib"* ]]
}

@test "forecast: today's partial day is shown as used but not projected" {
    # A burst this morning would otherwise be stretched over the whole month.
    usage_items secret-app:01:30 secret-app:02:30 secret-app:03:900
    GH_ACTIONS_COST_TODAY=2030-04-03 run "$SCRIPT" forecast someone
    [ "$status" -eq 0 ]
    [[ "$output" == *"used 960 of 3000"* ]]
    [[ "$output" == *"projected month-end: 900 "* ]]
}

@test "forecast: on day 1 there is nothing to project" {
    usage_items secret-app:01:500
    GH_ACTIONS_COST_TODAY=2030-04-01 run "$SCRIPT" forecast someone
    [ "$status" -eq 0 ]
    [[ "$output" == *"too early"* ]]
}

@test "forecast: broken input exits 2, not the warning code" {
    echo 'not json' >"$GH_ACTIONS_COST_USAGE_JSON"
    GH_ACTIONS_COST_TODAY=2030-04-03 run "$SCRIPT" forecast someone
    [ "$status" -eq 2 ]
}

# forecast through a stand-in gh that lists $1 as the repos and answers the
# billing call with the usage file.
forecast_with_repo_list() {
    mkdir -p "$TMP/bin"
    printf '%s\n' "$1" >"$TMP/listed.json"
    cat >"$TMP/bin/gh" <<STUB
#!/bin/bash
case "\$1 \$2" in
"repo list") cat "$TMP/listed.json" ;;
"api /users/someone/settings/billing/usage"*) cat "$TMP/usage.json" ;;
*) echo "unexpected gh \$*" >&2; exit 1 ;;
esac
STUB
    chmod +x "$TMP/bin/gh"
    run env -u GH_ACTIONS_COST_USAGE_JSON -u GH_ACTIONS_COST_REPOS_JSON PATH="$TMP/bin:$PATH" \
        GH_ACTIONS_COST_TODAY=2030-04-03 "$SCRIPT" forecast someone
}

@test "forecast: a list with a private repo is measured through gh" {
    usage_items secret-app:01:50 secret-app:02:50
    forecast_with_repo_list '[{"name":"open-lib","isPrivate":false},{"name":"secret-app","isPrivate":true}]'
    [ "$status" -eq 0 ]
    [[ "$output" == *"used 100 of 3000"* ]]
}

@test "forecast: an empty repo list exits 2 instead of reporting zero minutes as ok" {
    usage_items secret-app:01:150 secret-app:02:150
    forecast_with_repo_list '[]'
    [ "$status" -eq 2 ]
    [ "$output" = "gh_actions_cost: no private repos visible, so nothing could be measured" ]
}

@test "forecast: a list of public repos only exits 2, as private ones may be out of sight" {
    usage_items secret-app:01:150 secret-app:02:150
    forecast_with_repo_list '[{"name":"open-lib","isPrivate":false}]'
    [ "$status" -eq 2 ]
    [ "$output" = "gh_actions_cost: no private repos visible, so nothing could be measured" ]
}

@test "breakdown: each job is billed rounded up to a whole minute" {
    cat >"$GH_ACTIONS_COST_JOBS_JSON" <<'EOF'
[
 {"run_id":1,"workflow":"CI","job":"lint","started_at":"2030-04-01T00:00:00Z","completed_at":"2030-04-01T00:00:05Z"},
 {"run_id":2,"workflow":"CI","job":"lint","started_at":"2030-04-02T00:00:00Z","completed_at":"2030-04-02T00:00:05Z"},
 {"run_id":1,"workflow":"CI","job":"test","started_at":"2030-04-01T00:00:00Z","completed_at":"2030-04-01T00:01:01Z"}
]
EOF
    run "$SCRIPT" breakdown someone/secret-app 2030-04-01
    [ "$status" -eq 0 ]
    # 61 s → 2 billed; two 5 s jobs → 2 billed, 91% of it rounding.
    [[ "$output" == *$'2\t1\t49%\t1\tCI / test'* ]]
    [[ "$output" == *$'2\t0\t91%\t2\tCI / lint'* ]]
}

@test "breakdown: a skipped job is not billed" {
    cat >"$GH_ACTIONS_COST_JOBS_JSON" <<'EOF'
[
 {"run_id":1,"workflow":"Pages","job":"rollback","conclusion":"skipped",
  "started_at":"2030-04-01T00:00:00Z","completed_at":"2030-04-01T00:00:00Z"},
 {"run_id":1,"workflow":"CI","job":"test","conclusion":"success",
  "started_at":"2030-04-01T00:00:00Z","completed_at":"2030-04-01T00:01:01Z"}
]
EOF
    run "$SCRIPT" breakdown someone/app 2030-04-01
    [ "$status" -eq 0 ]
    [[ "$output" == *$'2\t1\t49%\t1\tCI / test'* ]]
    [[ "$output" != *"rollback"* ]]
}

@test "merge: six 30-second jobs in one run bill as three serial minutes" {
    local jobs=() i
    for i in {1..6}; do
        jobs+=("$(jq -cn --argjson i "$i" '{run_id:1,workflow:"CI",job:("job" + ($i|tostring)),
            started_at:"2030-04-01T00:00:00Z",completed_at:"2030-04-01T00:00:30Z"}')")
    done
    printf '[%s]\n' "$(IFS=,; echo "${jobs[*]}")" >"$GH_ACTIONS_COST_JOBS_JSON"
    run "$SCRIPT" merge someone/secret-app 2030-04-01
    [ "$status" -eq 0 ]
    [[ "$output" == *$'1\t6\t3\t3\tCI'* ]]
}

@test "merge: skipped jobs are excluded from both totals" {
    cat >"$GH_ACTIONS_COST_JOBS_JSON" <<'EOF'
[
 {"run_id":1,"workflow":"CI","job":"run","conclusion":"success",
  "started_at":"2030-04-01T00:00:00Z","completed_at":"2030-04-01T00:00:30Z"},
 {"run_id":1,"workflow":"CI","job":"skip","conclusion":"skipped",
  "started_at":"2030-04-01T00:00:00Z","completed_at":"2030-04-01T00:10:00Z"}
]
EOF
    run "$SCRIPT" merge someone/secret-app 2030-04-01
    [ "$status" -eq 0 ]
    [[ "$output" == *$'1\t1\t1\t0\tCI'* ]]
}

@test "merge: distinct runs are rounded separately" {
    cat >"$GH_ACTIONS_COST_JOBS_JSON" <<'EOF'
[
 {"run_id":1,"workflow":"CI","job":"one","started_at":"2030-04-01T00:00:00Z","completed_at":"2030-04-01T00:00:30Z"},
 {"run_id":2,"workflow":"CI","job":"two","started_at":"2030-04-01T00:00:00Z","completed_at":"2030-04-01T00:00:30Z"}
]
EOF
    run "$SCRIPT" merge someone/secret-app 2030-04-01
    [ "$status" -eq 0 ]
    [[ "$output" == *$'2\t2\t2\t0\tCI'* ]]
}

@test "merge: a job that ran 0 seconds still bills a minute" {
    cat >"$GH_ACTIONS_COST_JOBS_JSON" <<'EOF'
[
 {"run_id":1,"workflow":"CI","job":"one","started_at":"2030-04-01T00:00:00Z","completed_at":"2030-04-01T00:00:00Z"},
 {"run_id":1,"workflow":"CI","job":"two","started_at":"2030-04-01T00:00:00Z","completed_at":"2030-04-01T00:00:00Z"}
]
EOF
    run "$SCRIPT" merge someone/secret-app 2030-04-01
    [ "$status" -eq 0 ]
    [[ "$output" == *$'1\t2\t1\t1\tCI'* ]]
}

@test "merge: a month of jobs larger than one argument still prints a table" {
    jq -cn '[range(1500) | {run_id: ., workflow: "CI", job: "test",
        started_at: "2030-04-01T00:00:00Z", completed_at: "2030-04-01T00:00:30Z"}]' \
        >"$GH_ACTIONS_COST_JOBS_JSON"
    run "$SCRIPT" merge someone/secret-app 2030-04-01
    [ "$status" -eq 0 ]
    [[ "$output" == *$'1500\t1500\t1500\t0\tCI'* ]]
}

@test "merge: missing run_id exits 2" {
    echo '[{"workflow":"CI","job":"test","started_at":"2030-04-01T00:00:00Z","completed_at":"2030-04-01T00:00:30Z"}]' \
        >"$GH_ACTIONS_COST_JOBS_JSON"
    run "$SCRIPT" merge someone/secret-app 2030-04-01
    [ "$status" -eq 2 ]
    [[ "$output" == *"must include run_id"* ]]
}

@test "no subcommand prints usage and exits 2" {
    run "$SCRIPT"
    [ "$status" -eq 2 ]
    [[ "$output" == *"forecast"* ]]
}

# A stand-in for gh: GH_STUB_RUNS_<YYYYMMDD>_<page> holds that page's run ids
# (GH_STUB_DAYTOTAL_<YYYYMMDD> overrides the day's total_count),
# a jobs call answers one 61 s job as a single line (xargs -P 8 runs the stub in
# parallel, and a job split over two writes can interleave with another's),
# rate_limit and total_count are fixed.
stub_gh() {
    mkdir -p "$TMP/bin"
    cat >"$TMP/bin/gh" <<'STUB'
#!/bin/bash
url=$2
case "$url" in
rate_limit) echo "${GH_STUB_REMAINING:-5000}" ;;
*per_page=1) echo "${GH_STUB_TOTAL:-0}" ;;
*/jobs*)
    echo '{"workflow":"CI","job":"site","started_at":"2030-04-01T00:00:00Z","completed_at":"2030-04-01T00:01:01Z"}' ;;
*created=*)
    day=$(sed -E 's/.*created=([0-9-]+).*/\1/' <<<"$url" | tr -d -)
    page=$(sed -E 's/.*page=([0-9]+).*/\1/' <<<"$url")
    total_var="GH_STUB_DAYTOTAL_${day}"
    all=""
    for v in $(compgen -v "GH_STUB_RUNS_${day}_"); do all="$all ${!v}"; done
    set -- $all
    echo "${!total_var:-$#}"
    var="GH_STUB_RUNS_${day}_${page}"
    for id in ${!var:-}; do echo "$id"; done ;;
esac
STUB
    chmod +x "$TMP/bin/gh"
    PATH="$TMP/bin:$PATH"
    unset GH_ACTIONS_COST_JOBS_JSON
}

@test "stub gh: a job answers in one write, so parallel calls cannot interleave their lines" {
    stub_gh
    run gh api "/repos/someone/secret-app/actions/runs/1/jobs?per_page=100"
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 1 ]
    jq -e . <<<"$output" >/dev/null
}

@test "breakdown: runs are fetched day by day, every page, so a busy day is not cut off" {
    stub_gh
    # The month-wide search caps at 1,000 runs; per-day pages must all be read.
    export GH_STUB_RUNS_20300401_1="1 2" GH_STUB_RUNS_20300401_2="3" GH_STUB_RUNS_20300403_1="4"
    GH_ACTIONS_COST_TODAY=2030-04-03 run "$SCRIPT" breakdown someone/secret-app 2030-04-01
    [ "$status" -eq 0 ]
    [[ "$output" == *$'8\t4\t49%\t4\tCI / site'* ]]
}

@test "breakdown: refuses up front when the runs would eat most of the API budget" {
    stub_gh
    export GH_STUB_TOTAL=2100 GH_STUB_REMAINING=4000
    GH_ACTIONS_COST_TODAY=2030-04-03 run "$SCRIPT" breakdown someone/secret-app 2030-04-01
    [ "$status" -eq 2 ]
    [[ "$output" == *"2100 runs"* ]]
}

@test "breakdown: a day with more runs than a query returns stops instead of under-counting" {
    stub_gh
    export GH_STUB_RUNS_20300401_1="1 2" GH_STUB_DAYTOTAL_20300401=1400
    GH_ACTIONS_COST_TODAY=2030-04-01 run "$SCRIPT" breakdown someone/secret-app 2030-04-01
    [ "$status" -ne 0 ]
    [[ "$output" == *"2030-04-01 has 1400 runs"* ]]
}

@test "breakdown: a SINCE that is not YYYY-MM-DD is refused, not read as an empty month" {
    stub_gh
    GH_ACTIONS_COST_TODAY=2030-04-03 run "$SCRIPT" breakdown someone/secret-app 2030-4-1
    [ "$status" -eq 2 ]
    [[ "$output" == *"SINCE must be YYYY-MM-DD"* ]]
}

@test "forecast: a pace that dropped is projected from the last week, not the month average" {
    # Heavy early, light since: the month average (170/day) would warn at 170%,
    # but the last days run at 20/day, so the month ends near 760.
    usage_items secret-app:01:400 secret-app:02:400 secret-app:03:20 secret-app:04:20 secret-app:05:20 \
        secret-app:06:20 secret-app:07:20 secret-app:08:20 secret-app:09:20 secret-app:10:20
    GH_ACTIONS_COST_TODAY=2030-04-11 run "$SCRIPT" forecast someone
    [ "$status" -eq 0 ]
    [[ "$output" == *"status: ok"* ]]
    [[ "$output" == *"last 7 days 20/day"* ]]
}
