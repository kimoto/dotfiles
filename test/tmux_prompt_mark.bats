#!/usr/bin/env bats

# The tmux OSC 133;A prompt-mark hook in .zshrc must add its marker once.
#
# _tmux_prompt_mark runs as a precmd hook so tmux can track prompt positions
# (next-prompt/previous-prompt in copy mode). $PROMPT is a persistent shell
# variable (starship sets it once, to a string containing a `$(...)` command
# substitution that zsh re-evaluates at render time) — nothing resets it
# between precmd calls. Without the guard, every prompt draw in a long-lived
# tmux session adds another marker, so $PROMPT — and the escape bytes sent to
# the terminal on every render — grows without bound.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
}

@test "_tmux_prompt_mark does not grow PROMPT across repeated precmd cycles" {
  run zsh -f -c "
    export ZDOTDIR='$REPO_ROOT'
    export DOTFILES_NO_SYNC_CHECK=1
    export DOTFILES_NO_BREW_CHECK=1
    export TMUX=/tmp/fake-tmux-socket,1,0
    source '$REPO_ROOT/.zshrc' >/dev/null 2>&1
    for i in 1 2 3 4 5; do
      _tmux_prompt_mark
      print -r -- \${#PROMPT}
    done
  "
  [ "$status" -eq 0 ]
  # lines[0] is the first call (establishes the marker, expected to grow once);
  # every call after that must be a no-op on length.
  [ "${lines[1]}" -eq "${lines[2]}" ]
  [ "${lines[2]}" -eq "${lines[3]}" ]
  [ "${lines[3]}" -eq "${lines[4]}" ]
}

@test "output marks pair up, carry the exit status, and skip an empty Enter" {
  # CI is cleared: .zshrc turns err_exit on under it, and the failing command
  # this feeds in would end the shell.
  run env CI= zsh -f -c "
    export ZDOTDIR='$REPO_ROOT'
    export DOTFILES_NO_SYNC_CHECK=1
    export DOTFILES_NO_BREW_CHECK=1
    export TMUX=/tmp/fake-tmux-socket,1,0
    source '$REPO_ROOT/.zshrc' >/dev/null 2>&1
    { _tmux_output_start; (exit 3); _tmux_output_end; _tmux_output_end } | od -An -c | tr -d ' \n'
  "
  [ "$status" -eq 0 ]
  [ "$output" = '033]133;C\a033]133;D;3\a' ]
}
