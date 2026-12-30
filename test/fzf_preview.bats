#!/usr/bin/env bats

# Tests for bin/fzf_preview.sh, the Ctrl-T preview in .zshrc.
#
# What these pin down: images reach chafa sized to the preview pane, everything
# else still reaches bat, a machine without chafa still gets a preview, and
# .zshrc's FZF_CTRL_T_OPTS passes the whole line ({}) so filenames with spaces
# reach the preview script as one argument.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # .zshrc is sourced whole, and anything in it that runs git must not see
  # the checkout's own config.
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/git_fixture_helpers.sh"
  isolate_git_env
  # shellcheck source=test/tmux_private_tmpdir.sh
  . "$REPO_ROOT/test/tmux_private_tmpdir.sh"
  TMP="$(mktemp -d)"
  mkdir -p "$TMP/bin"
  # Stand-ins that print how they were called, so the real tools, installed or
  # not, stay out of reach.
  for t in bat chafa; do
    printf '#!/bin/sh\necho "%s $*"\n' "$t" >"$TMP/bin/$t"
    chmod +x "$TMP/bin/$t"
  done
  ln -s "$(command -v sh)" "$TMP/bin/sh"
}

teardown() {
  sweep_private_tmux_tmpdir
  rm -rf "$TMP"
}

preview() {
  run env PATH="$TMP/bin" FZF_PREVIEW_COLUMNS=40 FZF_PREVIEW_LINES=10 \
    "$TMP/bin/sh" "$REPO_ROOT/bin/fzf_preview.sh" "$1"
}

# Prepare a throwaway HOME pointing at this checkout's .zshrc, with a failing
# sheldon stub ahead of Homebrew so sourcing .zshrc stays fast and offline.
make_zsh_home() {
  local home="$1"
  mkdir -p "$home/.local/bin"
  ln -s "$REPO_ROOT/.zshrc" "$home/.zshrc"
  printf '#!/bin/sh\nexit 1\n' >"$home/.local/bin/sheldon"
  chmod +x "$home/.local/bin/sheldon"
}

# Load the real FZF_CTRL_T_OPTS from .zshrc and drive real fzf inside a
# throwaway tmux pane on one candidate line, recording the exact argv that
# bin/fzf_preview.sh passes to bat (argc=<N>, then one arg=<value> per line).
run_ctrl_t_preview() {
  local candidate="$1"
  # shellcheck source=bin/brew_lib.sh
  . "$REPO_ROOT/bin/brew_lib.sh"
  load_brew
  command -v zsh >/dev/null 2>&1 || skip "zsh not installed"
  command -v fzf >/dev/null 2>&1 || skip "fzf not installed"
  command -v tmux >/dev/null 2>&1 || skip "tmux not installed"

  local home="$TMP/home" stub="$TMP/ctrl-t-bin" record="$TMP/recorded"
  local input="$TMP/input" runner="$TMP/run.sh" tmux_conf="$TMP/tmux.conf"
  local status_file="$TMP/fzf_status" sock="fzf_preview_$$_${BATS_TEST_NUMBER:-0}"
  local zsh_bin i=0
  zsh_bin="$(command -v zsh)"

  make_zsh_home "$home"
  mkdir -p "$stub"
  printf '%s\n' "$candidate" >"$input"
  rm -f "$record" "$status_file"

  cat >"$stub/bat" <<'EOF'
#!/bin/sh
out="${FZF_PREVIEW_RECORD:?}"
{
  printf 'argc=%d\n' "$#"
  for a in "$@"; do
    printf 'arg=%s\n' "$a"
  done
} >"$out.$$"
mv -f "$out.$$" "$out"
EOF
  chmod +x "$stub/bat"

  # Keep the pane readable if fzf exits before the preview runs.
  printf 'set -g remain-on-exit on\n' >"$tmux_conf"

  # Run through a helper script so FZF_CTRL_T_OPTS (which carries quotes and
  # newlines in $OPENER) never passes through tmux's shell quoting.
  cat >"$runner" <<'EOF'
#!/bin/sh
exec "$TEST_ZSH_BIN" -f -c '
  source "$ZDOTDIR/.zshrc" >/dev/null 2>&1
  if [[ -z "$FZF_CTRL_T_OPTS" ]]; then
    print -u2 "FZF_CTRL_T_OPTS is empty"
    printf "2\n" >"$TEST_STATUS_FILE"
    exit 2
  fi
  PATH="$TEST_STUB_BIN:$PATH" \
    FZF_DEFAULT_OPTS="$FZF_CTRL_T_OPTS" \
    FZF_DEFAULT_OPTS_FILE="" \
    fzf <"$TEST_INPUT" >/dev/null
  printf "%s\n" "$?" >"$TEST_STATUS_FILE"
'
EOF
  chmod +x "$runner"

  private_tmux_tmpdir
  unset TMUX TMUX_PANE
  env CI= \
    HOME="$home" \
    ZDOTDIR="$home" \
    XDG_CONFIG_HOME="$home/.config" \
    XDG_CACHE_HOME="$home/.cache" \
    XDG_DATA_HOME="$home/.local/share" \
    DOTFILES_NO_SYNC_CHECK=1 \
    DOTFILES_NO_BREW_CHECK=1 \
    DOTFILES_NO_MISE_CHECK=1 \
    DOTFILES_NO_USAGE_LOG=1 \
    SHELL=/bin/sh \
    TERM=xterm-256color \
    TEST_ZSH_BIN="$zsh_bin" \
    TEST_STUB_BIN="$stub" \
    TEST_INPUT="$input" \
    TEST_STATUS_FILE="$status_file" \
    FZF_PREVIEW_RECORD="$record" \
    tmux -L "$sock" -f "$tmux_conf" new-session -d -x 200 -y 50 /bin/sh "$runner"

  while [ ! -s "$record" ] && [ ! -f "$status_file" ] && [ "$i" -lt 150 ]; do
    i=$((i + 1))
    sleep 0.1
  done

  if [ ! -s "$record" ]; then
    echo "preview did not run (fzf_status=$(cat "$status_file" 2>/dev/null || echo running))" >&2
    tmux -L "$sock" capture-pane -p >&2 2>/dev/null || true
    tmux -L "$sock" kill-server 2>/dev/null || true
    return 1
  fi

  RECORDED="$(cat "$record")"
  tmux -L "$sock" kill-server 2>/dev/null || true
}

@test "an image is drawn by chafa at the preview pane's size" {
  preview photo.png
  [ "$status" -eq 0 ]
  [ "$output" = "chafa --format symbols --animate off --size 40x10 photo.png" ]
}

@test "an upper-case image extension still reaches chafa" {
  preview IMG_0001.JPG
  [[ "$output" == "chafa "* ]]
}

@test "a text file goes to bat" {
  preview notes.md
  [ "$output" = "bat --color=always notes.md" ]
}

@test "without chafa an image falls back to bat" {
  rm "$TMP/bin/chafa"
  preview photo.png
  [ "$status" -eq 0 ]
  [ "$output" = "bat --color=always photo.png" ]
}

@test "a filename with spaces reaches bat as one argument" {
  local stub="$TMP/argv-bin"
  mkdir -p "$stub"
  cat >"$stub/bat" <<'EOF'
#!/bin/sh
printf 'argc=%d\n' "$#"
for a in "$@"; do
  printf 'arg=%s\n' "$a"
done
EOF
  chmod +x "$stub/bat"
  ln -s "$(command -v sh)" "$stub/sh"

  run env PATH="$stub" "$stub/sh" "$REPO_ROOT/bin/fzf_preview.sh" "My Notes.md"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'argc=2\narg=--color=always\narg=My Notes.md')" ]
}

@test "FZF_CTRL_T_OPTS passes the whole line ({}) to bin/fzf_preview.sh" {
  command -v zsh >/dev/null 2>&1 || skip "zsh not installed"
  local home="$TMP/home" real_root ctrl_t_opts
  make_zsh_home "$home"
  real_root="$(cd "$REPO_ROOT" && pwd -P)"
  ctrl_t_opts="$(env CI= \
    HOME="$home" \
    ZDOTDIR="$home" \
    XDG_CONFIG_HOME="$home/.config" \
    XDG_CACHE_HOME="$home/.cache" \
    XDG_DATA_HOME="$home/.local/share" \
    DOTFILES_NO_SYNC_CHECK=1 \
    DOTFILES_NO_BREW_CHECK=1 \
    DOTFILES_NO_MISE_CHECK=1 \
    DOTFILES_NO_USAGE_LOG=1 \
    zsh -f -c 'source "$ZDOTDIR/.zshrc" >/dev/null 2>&1; print -rn -- "$FZF_CTRL_T_OPTS"')"
  [[ "$ctrl_t_opts" == *"--preview '$real_root/bin/fzf_preview.sh {}'"* ]]
}

@test "Ctrl-T preview passes a filename with spaces as one argument" {
  run_ctrl_t_preview "My Notes.md"
  [ "$RECORDED" = "$(printf 'argc=2\narg=--color=always\narg=My Notes.md')" ]
}

@test "Ctrl-T preview still passes a filename without spaces as before" {
  run_ctrl_t_preview "notes.md"
  [ "$RECORDED" = "$(printf 'argc=2\narg=--color=always\narg=notes.md')" ]
}
