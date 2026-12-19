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
