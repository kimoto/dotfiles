#!/usr/bin/env bats

# The shared counter behind the Neovim and Hammerspoon use counts runs in plain
# LuaJIT, so CI checks it without a Mac. If it lets a non-name through, keys'
# text could reach the file; if it drops uses, the weekly look misreads them.

setup() {
    cd "$BATS_TEST_DIRNAME/.." || exit 1
    WORK="$(mktemp -d)"
}

teardown() {
    rm -rf "$WORK"
}

@test "usage counter: every rule holds" {
    run luajit test/usage_tsv_test.lua "$WORK"
    [ "$status" -eq 0 ]
    [ "$output" = "ok" ]
}

@test "the report lists a counter's names never pressed" {
    mkdir -p "$WORK/nvim-usage"
    printf '%s\twindow-focus-right\t2\n%s\twindow-fo\n' "$(date +%F)" "$(date +%F)" >"$WORK/nvim-usage/usage.tsv"
    printf 'clear-search-highlight\nwindow-focus-right\n' >"$WORK/nvim-usage/names"
    XDG_STATE_HOME="$WORK" run bin/usage_tsv_report.sh nvim
    [ "$status" -eq 0 ]
    [ "$output" = "$(printf '2\twindow-focus-right\n0\tclear-search-highlight')" ]
}

# Without its names the report would print only used rows, and read as "nothing is unused".
@test "the report fails when the names cannot be read" {
    printf '%s\tzoom\t2\n' "$(date +%F)" >"$WORK/usage.tsv"
    for tool in tmux zsh nvim hammerspoon; do
        USAGE_TSV_DIR="$WORK" run bin/usage_tsv_report.sh "$tool" --conf "$WORK/nope"
        [ "$status" -eq 1 ]
        [ "$output" = "usage_tsv_report.sh: no counted names in $WORK/nope" ]
    done
}

@test "the report fails when the names source holds no name" {
    printf '%s\tzoom\t2\n' "$(date +%F)" >"$WORK/usage.tsv"
    : >"$WORK/empty"
    for tool in tmux nvim; do
        USAGE_TSV_DIR="$WORK" run bin/usage_tsv_report.sh "$tool" --conf "$WORK/empty"
        [ "$status" -eq 1 ]
        [ "$output" = "usage_tsv_report.sh: no counted names in $WORK/empty" ]
    done
}

@test "the zsh report fails when the zsh config cannot be read" {
    mkdir "$WORK/bin"
    printf '#!/bin/sh\n' >"$WORK/bin/used.sh"
    chmod +x "$WORK/bin/used.sh"
    printf '%s\tused.sh\t2\n' "$(date +%F)" >"$WORK/usage.tsv"
    USAGE_REPORT_CONFIG="$WORK/nope" USAGE_TSV_DIR="$WORK" run bin/usage_tsv_report.sh zsh --conf "$WORK/bin"
    [ "$status" -eq 1 ]
    [[ "$output" == *"usage_report.sh --defined failed"* ]]
    [[ "$output" != *"no counted names"* ]]
}

@test "the zsh report fails when the bin directory holds no script" {
    mkdir "$WORK/bin"
    printf 'not a script\n' >"$WORK/bin/readme"
    printf '%s\tused.sh\t2\n' "$(date +%F)" >"$WORK/usage.tsv"
    USAGE_TSV_DIR="$WORK" run bin/usage_tsv_report.sh zsh --conf "$WORK/bin"
    [ "$status" -eq 1 ]
    [ "$output" = "usage_tsv_report.sh: no counted names in $WORK/bin" ]
}

# As a person types it: no --conf.
@test "tmux names come from ~/.tmux.conf by default" {
    printf '%s\tzoom\t2\n' "$(date +%F)" >"$WORK/usage.tsv"
    printf 'bind z run "@uses \" zoom\""\nbind y set -ga @uses " never-pressed"\n' >"$WORK/.tmux.conf"
    HOME="$WORK" USAGE_TSV_DIR="$WORK" run bin/usage_tsv_report.sh tmux
    [ "$status" -eq 0 ]
    [ "$output" = "$(printf '2\tzoom\n0\tnever-pressed')" ]
}

@test "zsh names come from this repo's bin/ and zsh config by default" {
    printf '%s\tkeys.sh\t2\n' "$(date +%F)" >"$WORK/usage.tsv"
    USAGE_TSV_DIR="$WORK" run bin/usage_tsv_report.sh zsh
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "$(printf '2\tkeys.sh')" ]
    grep -qx "$(printf '0\tusage_tsv_report.sh')" <<<"$output"
    grep -qx "$(printf '0\tmac-doctor')" <<<"$output"
}
