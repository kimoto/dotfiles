#!/usr/bin/env bats

# The usage log: the .zshrc preexec hook keeps command names, and for a few
# tools their subcommand and option names; usage_counts.sh counts them over a
# window of days. What matters most is that no value ever reaches the log,
# since everything typed passes through it.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # .zshrc is sourced whole, and anything in it that runs git must not see
  # the checkout's own config.
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/git_fixture_helpers.sh"
  isolate_git_env
  WORK="$(mktemp -d)"
  export XDG_STATE_HOME="$WORK/state" DOTFILES_USAGE_LOG=1
  # .zshrc sources ~/.zshrc.local, which may turn the log on: keep it out.
  export HOME="$WORK/home"
  mkdir -p "$HOME"
  LOG_DIR="$XDG_STATE_HOME/dotfiles/usage"
  OWN_TSV="$XDG_STATE_HOME/zsh-usage/usage.tsv"
}

teardown() {
  rm -rf "$WORK"
}

# Runs the hook on each argument as if it were a typed command line.
type_commands() {
  local lines="" line
  for line in "$@"; do
    printf -v line "%q" "$line"
    lines+="_usage_log_record $line"$'\n'
  done
  run zsh -f -c "
    export ZDOTDIR='$REPO_ROOT' DOTFILES_NO_SYNC_CHECK=1 DOTFILES_NO_BREW_CHECK=1 DOTFILES_NO_MISE_CHECK=1
    source '$REPO_ROOT/.zshrc' >/dev/null 2>&1
    $lines
  "
}

logged() {
  cat "$LOG_DIR"/*.log
}

@test "the hook logs the name in each command position and no argument" {
  mkdir -p "$WORK/bin"
  printf '#!/bin/sh\n' >"$WORK/bin/x.sh"
  chmod +x "$WORK/bin/x.sh"
  type_commands \
    "FOO=secret sudo -E git commit -m \"token abc\" | grep needle && $WORK/bin/x.sh /private/path; echo hi"
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  [ "$(logged)" = "$(printf 'git commit -m\ngrep\nx.sh\necho')" ]
  ! grep -rqE 'secret|token|needle|private|hi' "$LOG_DIR"
}

@test "a subcommand tool keeps its subcommand and option names, never a value" {
  type_commands 'git log --oneline -n 5' 'git commit -mSECRET --message=SECRET2' \
    'systemctl --user restart foo' 'git commit -m "a > b" --amend' \
    'gh repo view org/private' 'git -C /private/dir log' 'git log -- -secret' \
    'git push origin main' 'git' 'ls -la /private' 'git hunterpass' \
    'gh secret set X --body --hunter2pass'
  [ "$status" -eq 0 ]
  local want='git log --oneline -n\ngit commit -m --message\nsystemctl restart --user\ngit commit -m --amend'
  want+='\ngh repo\ngit log -C\ngit log\ngit push\ngit\nls\ngit\ngh secret --body'
  # shellcheck disable=SC2059
  [ "$(logged)" = "$(printf "$want")" ]
  ! grep -rqE 'SECRET|private|origin|main|oneline -n 5|hunter' "$LOG_DIR"
}

@test "a function named like a subcommand tool keeps its name only" {
  printf 'tmux() { :; }\n' >"$HOME/.zshrc.local"
  type_commands 'tmux myproject'
  [ "$status" -eq 0 ]
  [ "$(logged)" = "tmux" ]
}

@test "a word zsh would not run is dropped, so a mistyped password never lands" {
  type_commands 'hunter2pass' 'xK9fQ2mZ7pL4wR8tY1vB6nC3' '"$EDITOR" notes.txt' \
    "'quoted cmd' arg" '$(curl evil)' './missing.sh' 'ls'
  [ "$status" -eq 0 ]
  [ "$(logged)" = "ls" ]
}

@test "the command inside a loop is logged, not its keywords or its list" {
  type_commands 'for pkg in git cat; do grep x; done' 'if true; then sort; fi' '[[ -n ls ]] && wc' \
    'case x in a) ls;; *) cat;; esac'
  [ "$status" -eq 0 ]
  [ "$(logged)" = "$(printf 'grep\ntrue\nsort\nwc\nls\ncat')" ]
}

@test "nothing after a word that is not a command is logged" {
  type_commands 'nosuchcmd -u git' 'mytypo cat file' 'sudo mytypo cat secretfile'
  [ "$status" -eq 0 ]
  [ ! -e "$LOG_DIR" ]
}

@test "redirections before the command and declaration builtins are logged right" {
  type_commands '<input.txt grep foo' '2>/dev/null sort' 'export PATH=/x' 'typeset -f ls'
  [ "$status" -eq 0 ]
  [ "$(logged)" = "$(printf 'grep\nsort\nexport\ntypeset')" ]
}

@test "a command given as ~/path is found" {
  export HOME="$WORK"
  mkdir -p "$WORK/bin"
  printf '#!/bin/sh\n' >"$WORK/bin/tool.sh"
  chmod +x "$WORK/bin/tool.sh"
  type_commands '~/bin/tool.sh arg'
  [ "$status" -eq 0 ]
  [ "$(logged)" = "tool.sh" ]
}

@test "a heredoc body is never read" {
  type_commands $'cat <<EOF >conf\ns3cr3tPassw0rd\nls\nEOF'
  [ "$status" -eq 0 ]
  [ "$(logged)" = "cat" ]
}

@test "the first command of a day creates its file and the directory is private" {
  # The clock is read on both sides, as the hook may run across midnight.
  local before after
  before="$(date +%Y-%m-%d).log"
  type_commands 'ls' 'ls'
  after="$(date +%Y-%m-%d).log"
  [ "$status" -eq 0 ]
  local f
  for f in "$LOG_DIR"/*; do
    [[ "${f##*/}" == "$before" || "${f##*/}" == "$after" ]] || return 1
  done
  [ "$(logged)" = "$(printf 'ls\nls')" ]
  [ "$(stat -c %a "$LOG_DIR" 2>/dev/null || stat -f %Lp "$LOG_DIR")" = 700 ]
}

@test "the log is off on a machine that did not turn it on" {
  unset DOTFILES_USAGE_LOG
  type_commands 'ls'
  [ "$status" -eq 0 ]
  [ ! -e "$LOG_DIR" ]
}

@test "DOTFILES_NO_USAGE_LOG turns the log off even where it is on" {
  export DOTFILES_NO_USAGE_LOG=1
  type_commands 'ls'
  [ "$status" -eq 0 ]
  [ ! -e "$LOG_DIR" ]
  [ ! -e "$OWN_TSV" ]
}

@test "own-name counts keep only this repo's aliases, functions and bin scripts" {
  unset DOTFILES_USAGE_LOG
  printf 'mine() { :; }\n' >"$HOME/.zshrc.local"
  type_commands 'll' 'echo hi | ll -a' 'mine' "$REPO_ROOT/bin/usage_counts.sh --days 3" \
    'git status' 'mv secretfile b' 'nosuchcmd ll'
  [ "$status" -eq 0 ]
  local today
  today=$(date +%F)
  [ "$(sort "$OWN_TSV")" = "$(printf '%s\tll\t2\n%s\tmv\t1\n%s\tusage_counts.sh\t1' "$today" "$today" "$today")" ]
  ! grep -qE 'echo|mine|git|secret|days|nosuchcmd' "$OWN_TSV"
  [ ! -e "$LOG_DIR" ]
}

@test "own-name counts are written in batches, one day per batch" {
  run zsh -f -c "
    export ZDOTDIR='$REPO_ROOT' DOTFILES_NO_SYNC_CHECK=1 DOTFILES_NO_BREW_CHECK=1 DOTFILES_NO_MISE_CHECK=1
    source '$REPO_ROOT/.zshrc' >/dev/null 2>&1
    _usage_own_day=2000-01-01 _usage_own_counts=(ll 3) _usage_own_pending=3 _usage_own_since=\$EPOCHSECONDS
    _usage_log_record ll
    cat '$OWN_TSV'
    for i in {1..18}; do _usage_log_record ll; done
    [[ -e '$OWN_TSV' ]] && wc -l <'$OWN_TSV'
    _usage_log_record ll
    tail -n 1 '$OWN_TSV'
  "
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "$(printf '2000-01-01\tll\t3')" ]
  [ "${lines[1]// /}" = 1 ]
  [ "${lines[2]}" = "$(printf '%s\tll\t20' "$(date +%F)")" ]
}

# Runs the hook on a command line, then precmd as if the command took $2
# seconds, by moving the recorded start back instead of sleeping.
time_command() {
  printf -v line "%q" "$1"
  run zsh -f -c "
    export ZDOTDIR='$REPO_ROOT' DOTFILES_NO_SYNC_CHECK=1 DOTFILES_NO_BREW_CHECK=1 DOTFILES_NO_MISE_CHECK=1
    source '$REPO_ROOT/.zshrc' >/dev/null 2>&1
    _usage_log_record $line
    [[ -n \$_usage_wait_start ]] && _usage_wait_start=\$(( _usage_wait_start - $2 ))
    _usage_wait_record
  "
}

@test "a command that keeps the prompt a second or more is timed, by name only" {
  time_command 'make -j8 build TOKEN=secret | tee /private/out' 3
  [ "$status" -eq 0 ]
  [ "$(cat "$LOG_DIR"/*.wait)" = "$(printf '3\tmake | tee')" ]
  ! grep -rqE 'secret|private|build' "$LOG_DIR"/*.wait
}

@test "a quick command, an editor and a switched-off log leave no wait line" {
  time_command 'ls' 0.2
  time_command 'nvim notes.md' 60
  time_command 'git log | less' 30
  [ -z "$(cat "$LOG_DIR"/*.wait 2>/dev/null)" ]
  unset DOTFILES_USAGE_LOG
  time_command 'make' 9
  [ -z "$(cat "$LOG_DIR"/*.wait 2>/dev/null)" ]
}

counts() {
  USAGE_COUNTS_TODAY=2026-11-28 run "$REPO_ROOT/bin/usage_counts.sh" "$@"
}

write_day() {
  mkdir -p "$LOG_DIR"
  printf '%s\n' "${@:2}" >"$LOG_DIR/$1.log"
}

@test "counts cover the last 7 days by default, most used first" {
  write_day 2026-11-21 old old old
  write_day 2026-11-22 git ls
  write_day 2026-11-28 git rg git
  counts
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "# 2026-11-22 to 2026-11-28, 2 days logged" ]
  [ "${lines[1]}" = "$(printf '3\tgit')" ]
  [ "${lines[2]}" = "$(printf '1\tls')" ]
  [ "${lines[3]}" = "$(printf '1\trg')" ]
  [ "${#lines[@]}" -eq 4 ]
}

@test "--names counts a subcommand tool by its name alone" {
  write_day 2026-11-28 'git log --oneline' 'git push' 'git log --oneline' ls
  counts
  [ "${lines[1]}" = "$(printf '2\tgit log --oneline')" ]
  counts --names
  [ "${lines[1]}" = "$(printf '3\tgit')" ]
  [ "${lines[2]}" = "$(printf '1\tls')" ]
}

@test "--days and --all widen the window" {
  write_day 2026-11-01 old
  write_day 2026-11-28 git
  counts --days 1
  [ "${#lines[@]}" -eq 2 ]
  counts --days 28
  [ "${lines[0]}" = "# 2026-11-01 to 2026-11-28, 2 days logged" ]
  counts --all
  [[ "$output" == *"$(printf '1\told')"* ]]
}

@test "bad arguments and a missing log fail with a message" {
  counts --days 0
  [ "$status" -eq 2 ]
  counts --days x
  [ "$status" -eq 2 ]
  counts --bogus
  [ "$status" -eq 2 ]
  counts --all extra
  [ "$status" -eq 2 ]
  counts --days 3 --all
  [ "$status" -eq 2 ]
  counts --all --names
  [ "$status" -eq 1 ]
  counts
  [ "$status" -eq 1 ]
  [[ "$output" == *"no usage log yet"* ]]
}

@test "counts on a machine with the log off say it is off" {
  write_day 2026-11-28 git
  DOTFILES_USAGE_LOG= counts
  [ "$status" -eq 0 ]
  [[ "$output" == *"usage log is off here"* ]]
}

@test "an empty window says so" {
  write_day 2026-10-01 old
  counts
  [ "$status" -eq 0 ]
  [ "$output" = "# no days logged since 2026-11-22" ]
}

@test "the zsh report sums own names and lists the ones never typed" {
  mkdir -p "$WORK/bin" "$XDG_STATE_HOME/zsh-usage"
  printf '#!/bin/sh\n' >"$WORK/bin/used.sh"
  printf '#!/bin/sh\n' >"$WORK/bin/idle.sh"
  printf 'data\n' >"$WORK/bin/lib.txt"
  chmod +x "$WORK/bin/used.sh" "$WORK/bin/idle.sh"
  printf "alias al='ls'\nfn() { :; }\n_hidden() { :; }\n" >"$WORK/zshrc"
  local today
  today=$(date +%F)
  printf '%s\tal\t2\n%s\tused.sh\t1\n%s\tal\t1\n2000-01-01\tfn\t9\n' "$today" "$today" "$today" >"$OWN_TSV"
  USAGE_REPORT_CONFIG="$WORK/zshrc" run "$REPO_ROOT/bin/usage_tsv_report.sh" zsh --conf "$WORK/bin"
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '3\tal\n1\tused.sh\n0\tfn\n0\tidle.sh')" ]
}

@test "--wait ranks command lines by the seconds waited on them" {
  mkdir -p "$LOG_DIR"
  printf '5\tmake\n2\tgit push\n' >"$LOG_DIR/2026-11-01.wait"
  printf '4\tmake\n9\tgit push\nx\tjunk\n1\tawk\n' >"$LOG_DIR/2026-11-27.wait"
  printf '3\tmake | tee\n1\tmake\n' >"$LOG_DIR/2026-11-28.wait"
  counts --wait
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "# 2026-11-27 to 2026-11-28, 2 days logged" ]
  [ "${output#*$'\n'}" = "$(printf '9\t1\tgit push\n5\t2\tmake\n3\t1\tmake | tee\n1\t1\tawk')" ]
  counts --wait --names
  [ "$status" -eq 2 ]
}
