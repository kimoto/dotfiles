# shellcheck shell=bash
# shellcheck disable=SC2154 # bats' run sets status and output

# What the tests of bin/claude_public_privacy_check.sh share: a home with no network
# and no gh login, repos of a set visibility, and a stand-in for the reviewer, which
# flags the word "secretword".

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/git_fixture_helpers.sh"
  isolate_git_env
  CHECK="$REPO_ROOT/bin/claude_public_privacy_check.sh"
  TMP="$(mktemp -d)"
  export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state"
  mkdir -p "$HOME" "$XDG_STATE_HOME/public-privacy-check"
  # No network: a repo whose visibility a test does not set is one GitHub
  # hides, as it hides a private repo. A test that needs another answer puts
  # its own curl ahead of this one.
  mkdir -p "$TMP/nonet"
  printf '#!/bin/sh\nprintf "{}\\n404"\n' >"$TMP/nonet/curl"
  chmod +x "$TMP/nonet/curl"
  # Nor does gh answer, so its credentials never decide a test by accident.
  printf '#!/bin/sh\nexit 1\n' >"$TMP/nonet/gh"
  chmod +x "$TMP/nonet/gh"
  export PATH="$TMP/nonet:$PATH"
  # Records what it was asked, so a test can show the reviewer never ran.
  export ASKED="$TMP/asked"
  # shellcheck disable=SC2016 # expanded when the stand-in runs
  export PRIVACY_JUDGE='tee "$ASKED" | grep -q secretword &&
    echo "{\"private\":true,\"quotes\":[\"secretword\"],\"why\":\"names a relative\"}" ||
    echo "{\"private\":false}"'
}

teardown() {
  rm -rf "$TMP"
}

# visibility <owner> <repo> public|private: answer for is_public without the network.
visibility() {
  printf '%s\n' "$3" >"$XDG_STATE_HOME/public-privacy-check/$1%$2"
}

# mkrepo <owner/repo>: a repo whose origin is that GitHub repo, one commit in.
mkrepo() {
  REPO="$TMP/repo"
  mkdir -p "$REPO"
  git -C "$REPO" init -q
  git -C "$REPO" remote add origin "https://github.com/$1.git"
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
}

hook() {
  run bash -c 'printf "%s" "$1" | "$2"' _ "$1" "$CHECK"
}

# bash_hook <command>: the hook on a Bash call run in $REPO.
bash_hook() {
  hook "$(jq -nc --arg d "$REPO" --arg c "$1" --arg t "${TOOL:-Bash}" \
    '{tool_name: $t, cwd: $d, tool_input: {command: $c}}')"
}

# git_hooks_on <events...>: register git_hook_claude_privacy.sh in $REPO for
# those events under the names .gitconfig ships, link it into ~/bin as
# mklink.sh does, and undo isolate_git_env's switch-off of those names.
git_hooks_on() {
  local e name
  for e in "$@"; do
    name=commit
    [ "$e" = pre-push ] && name=push
    git -C "$REPO" config "hook.claude-privacy-$name.command" "git_hook_claude_privacy.sh $e"
    git -C "$REPO" config "hook.claude-privacy-$name.event" "$e"
  done
  mkdir -p "$HOME/bin"
  ln -sf "$REPO_ROOT/bin/git_hook_claude_privacy.sh" "$HOME/bin/git_hook_claude_privacy.sh"
  export GIT_CONFIG_VALUE_3=true GIT_CONFIG_VALUE_4=true
}

# hook_on_git <version> <command>: bash_hook with git reporting that version.
hook_on_git() {
  PATH="$(fake_git_version "$1"):$PATH" bash_hook "$2"
}

# outside_hook <command>: the hook on a Bash call run in a directory of no repo.
outside_hook() {
  rm -f "$ASKED"
  hook "$(jq -nc --arg d "$TMP" --arg c "$1" '{tool_name: "Bash", cwd: $d, tool_input: {command: $c}}')"
}

# stock_path: $TMP/stock, a PATH of only what is linked into it, with no timeout,
# where perl first notes its last arguments and a stand-in for claude flags
# "secretword". Git Bash copies where it should link, and a copy finds no DLL.
stock_path() {
  case "$(uname -s)" in MINGW* | MSYS*) skip "ln -s copies" ;; esac
  mkdir -p "$TMP/stock"
  for t in bash cat grep head jq sed sleep; do ln -s "$(command -v "$t")" "$TMP/stock/$t"; done
  cat >"$TMP/stock/perl" <<EOF
#!$BASH
printf '%s ' "\${@:4}" >"$TMP/limit"
exec "$(command -v perl)" "\$@"
EOF
  cat >"$TMP/stock/claude" <<EOF
#!$BASH
grep -q '^about the secretword' && p=true || p=false
echo "{\\"result\\":\\"{\\\\\\"private\\\\\\":\$p}\\"}"
EOF
  chmod +x "$TMP/stock/perl" "$TMP/stock/claude"
}

# on_stock <script> [args]: that bash script, with the library read, on that PATH.
on_stock() {
  local script=$1
  shift
  run env -u PRIVACY_JUDGE PATH="$TMP/stock" "$BASH" -c ". \"$REPO_ROOT/bin/claude_privacy_lib.sh\"; $script" _ "$@"
}

# judged <command>, refused <command>, passed <command>: the call was blocked by
# the reviewer; blocked with no reviewer asked, as its text could not be read; let
# through with no reviewer asked.
judged() {
  rm -f "$ASKED"
  bash_hook "$1"
  [ "$status" -eq 2 ] && [ -e "$ASKED" ] || { echo "not judged: $1: $output"; false; }
}

refused() {
  rm -f "$ASKED"
  bash_hook "$1"
  [ "$status" -eq 2 ] && [ ! -e "$ASKED" ] && [[ "$output" == *"could not be"*"reviewed"* ]] ||
    { echo "not refused: $1: $output"; false; }
}

passed() {
  rm -f "$ASKED"
  bash_hook "$1"
  [ "$status" -eq 0 ] && [ ! -e "$ASKED" ] || { echo "stopped: $1: $output"; false; }
}

# two_repos: $REPO is o/pub, public, and $TMP/priv is o/priv, private.
two_repos() {
  mkrepo o/pub
  visibility o pub public
  visibility o priv private
  git init -q "$TMP/priv"
  git -C "$TMP/priv" remote add origin https://github.com/o/priv.git
}
