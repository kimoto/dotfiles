#!/usr/bin/env bats

# Tests for bin/tmux_copy.sh, tmux's copy-command helper.
# Uses a minimal PATH (only_on_path) so real pbcopy/wl-copy/xclip/clip.exe on
# the host machine cannot answer in place of the stand-ins.

load path_helpers

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  SCRIPT="$REPO_ROOT/bin/tmux_copy.sh"
  WORK="$(mktemp -d)"
  STUB="$WORK/bin"
  SCRATCH_TMP="$WORK/tmp"
  mkdir -p "$SCRATCH_TMP"
  only_on_path "$STUB" sh cat mktemp rm
}

teardown() {
  rm -rf "$WORK"
}

make_tool() {
  local name="$1" body="$2"
  printf '#!/bin/sh\n%s\n' "$body" >"$STUB/$name"
  chmod +x "$STUB/$name"
}

run_copy() {
  local input_file="$1"
  run env TMPDIR="$SCRATCH_TMP" PATH="$STUB" "$SCRIPT" <"$input_file"
}

@test "pbcopy stays first and prevents later tools from running" {
  make_tool pbcopy "cat >'$WORK/pbcopy_out'"
  make_tool wl-copy ": >'$WORK/wl_called'; cat >/dev/null"
  make_tool xclip ": >'$WORK/xclip_called'; cat >/dev/null"
  make_tool clip.exe ": >'$WORK/clip_called'; cat >/dev/null"

  printf 'macOS 日本語\n\nline 2\n\n' >"$WORK/in"
  run_copy "$WORK/in"
  [ "$status" -eq 0 ]
  cmp "$WORK/in" "$WORK/pbcopy_out"
  [ ! -e "$WORK/wl_called" ]
  [ ! -e "$WORK/xclip_called" ]
  [ ! -e "$WORK/clip_called" ]
  [ -z "$(ls -A "$SCRATCH_TMP")" ]
}

@test "when wl-copy reads everything and fails, xclip gets the full text unchanged" {
  make_tool wl-copy "cat >'$WORK/wl_seen'; exit 1"
  make_tool xclip "printf '%s\n' \"\$*\" >'$WORK/xclip_args'; cat >'$WORK/xclip_out'"
  make_tool clip.exe ": >'$WORK/clip_called'; cat >/dev/null"

  printf '一行目 日本語\n\n三行目\n\n' >"$WORK/in"
  run_copy "$WORK/in"
  [ "$status" -eq 0 ]
  cmp "$WORK/in" "$WORK/wl_seen"
  cmp "$WORK/in" "$WORK/xclip_out"
  [ "$(cat "$WORK/xclip_args")" = "-selection clipboard -in" ]
  [ ! -e "$WORK/clip_called" ]
  [ -z "$(ls -A "$SCRATCH_TMP")" ]
}

@test "text without a trailing newline and empty input arrive unchanged" {
  make_tool wl-copy "cat >/dev/null; exit 1"
  make_tool xclip "cat >'$WORK/xclip_out'"

  printf '日本語 no newline' >"$WORK/no_nl"
  run_copy "$WORK/no_nl"
  [ "$status" -eq 0 ]
  cmp "$WORK/no_nl" "$WORK/xclip_out"

  : >"$WORK/empty"
  run_copy "$WORK/empty"
  [ "$status" -eq 0 ]
  cmp "$WORK/empty" "$WORK/xclip_out"
}

@test "when wl-copy succeeds, xclip and clip.exe are not called" {
  make_tool wl-copy "cat >'$WORK/wl_out'"
  make_tool xclip ": >'$WORK/xclip_called'; cat >/dev/null"
  make_tool clip.exe ": >'$WORK/clip_called'; cat >/dev/null"

  printf 'wayland text\n' >"$WORK/in"
  run_copy "$WORK/in"
  [ "$status" -eq 0 ]
  cmp "$WORK/in" "$WORK/wl_out"
  [ ! -e "$WORK/xclip_called" ]
  [ ! -e "$WORK/clip_called" ]
}

@test "falls all the way through failing pbcopy, wl-copy and xclip to clip.exe" {
  make_tool pbcopy "cat >/dev/null; exit 1"
  make_tool wl-copy "cat >/dev/null; exit 1"
  make_tool xclip "cat >/dev/null; exit 1"
  make_tool clip.exe "cat >'$WORK/clip_out'"

  printf 'wsl\n\nテスト\n\n' >"$WORK/in"
  run_copy "$WORK/in"
  [ "$status" -eq 0 ]
  cmp "$WORK/in" "$WORK/clip_out"
}

@test "exits 0 cleanly and removes its temp file when no clipboard tool exists" {
  printf 'headless text\n' >"$WORK/in"
  run_copy "$WORK/in"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -z "$(ls -A "$SCRATCH_TMP")" ]
}
