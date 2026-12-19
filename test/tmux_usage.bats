#!/usr/bin/env bats

# Tests for bin/tmux_usage_flush.sh and bin/usage_tsv_report.sh tmux, the counts
# that tell which tmux features are used. If the flush drops or doubles names,
# or the report hides unused ones, the weekly look improves the wrong thing.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  FLUSH="$REPO_ROOT/bin/tmux_usage_flush.sh"
  REPORT="$REPO_ROOT/bin/usage_tsv_report.sh"
  TMUX_USAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tmux_usage.XXXXXXXX")"
  export TMUX_USAGE_DIR
  TODAY="$(date +%F)"
}

teardown() {
  rm -rf "$TMUX_USAGE_DIR"
}

@test "flush counts each name once per use" {
  run "$FLUSH" zoom hunk zoom zoom
  [ "$status" -eq 0 ]
  [ "$(cat "$TMUX_USAGE_DIR/usage.tsv")" = "$(printf '%s\thunk\t1\n%s\tzoom\t3' "$TODAY" "$TODAY")" ]
}

@test "flush drops anything that is not a plain name" {
  run "$FLUSH" ok 'rm -rf' '/etc/passwd' UPPER "a;b"
  [ "$status" -eq 0 ]
  [ "$(cut -f2 "$TMUX_USAGE_DIR/usage.tsv")" = "ok" ]
}

@test "flush with no names writes nothing" {
  run "$FLUSH"
  [ "$status" -eq 0 ]
  [ ! -e "$TMUX_USAGE_DIR/usage.tsv" ]
}

@test "report sums the window and lists tagged features never used" {
  printf '%s\tzoom\t2\n%s\tzoom\t3\n%s\thunk\t1\n2000-01-01\told\t9\n' "$TODAY" "$TODAY" "$TODAY" \
    >"$TMUX_USAGE_DIR/usage.tsv"
  {
    printf 'bind z set -sa @uses " zoom" \\; resize-pane -Z\n'
    printf 'bind y set -sa @uses " extrakto" \\; run-shell x\n'
  } >"$TMUX_USAGE_DIR/conf"
  run "$REPORT" tmux --days 7 --conf "$TMUX_USAGE_DIR/conf"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '5\tzoom\n1\thunk\n0\textrakto')" ]
}

@test "report says so when nothing has been recorded" {
  run "$REPORT" tmux
  [ "$status" -eq 1 ]
  [[ "$output" == *"no counts yet"* ]]
}

@test "every tag in .tmux.conf is a name the flush keeps" {
  tags="$(grep -oE '@uses " [^"]*"' "$REPO_ROOT/.tmux.conf" | sed 's/^@uses " //; s/"$//')"
  [ -n "$tags" ]
  run grep -vE '^[a-z][a-z0-9-]{0,39}$' <<<"$tags"
  [ "$output" = "" ]
}
