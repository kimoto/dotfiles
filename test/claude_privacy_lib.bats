#!/usr/bin/env bats

# Tests for bin/claude_privacy_lib.sh called on its own, for the answers its two
# callers only see from outside: which verdicts let a text through, and what a
# visibility lookup that got no clear answer counts as.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/git_fixture_helpers.sh"
  isolate_git_env
  TMP="$(mktemp -d)"
  export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state"
  CACHE="$XDG_STATE_HOME/public-privacy-check/o%r"
  mkdir -p "$HOME" "$TMP/bin"
  export PATH="$TMP/bin:$PATH"
  unset PRIVACY_JUDGE
  # Nothing here may reach the network or a real login; a test that needs an
  # answer writes its own stand-in over these.
  stub curl 'exit 7'
  stub gh 'exit 1'
  stub claude 'exit 1'
}

teardown() {
  rm -rf "$TMP"
}

# stub <name> <shell code>: a stand-in on PATH that notes it was called.
stub() {
  printf '#!/bin/bash\necho "$*" >>"%s/%s.calls"\n%s\n' "$TMP" "$1" "$2" >"$TMP/bin/$1"
  chmod +x "$TMP/bin/$1"
}

# without <name>: WITHOUT is a PATH where that command is not installed. Git Bash
# copies where it should link, and a copy finds no DLL.
without() {
  case "$(uname -s)" in MINGW* | MSYS*) skip "ln -s copies" ;; esac
  local dir d name
  dir="$TMP/without-$1"
  mkdir -p "$dir"
  for name in bash cat cut date find grep head jq mkdir perl rm sed timeout tr; do
    d=$(command -v "$name") && ln -s "$d" "$dir/$name"
  done
  for d in "$TMP"/bin/*; do ln -s "$d" "$dir/${d##*/}"; done
  rm -f "$dir/$1"
  WITHOUT=$dir
}

# lib <script>: that bash script with the library read.
lib() {
  run bash -c ". \"$REPO_ROOT/bin/claude_privacy_lib.sh\"; $1"
}

@test "privacy_verdict: a private verdict refuses and quotes what it found" {
  export PRIVACY_JUDGE='echo "{\"private\":true,\"quotes\":[\"my street\"],\"why\":\"an address\"}"'
  lib 'privacy_verdict <<<text'
  [ "$status" -eq 1 ]
  [[ "$output" == *'- "my street"'* ]]
  [[ "$output" == *"Why: an address"* ]]
}

@test "privacy_verdict: a public verdict passes in silence" {
  export PRIVACY_JUDGE='echo "{\"private\":false}"'
  lib 'privacy_verdict <<<text'
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "privacy_verdict: an answer that is no verdict refuses as unreviewed" {
  local answer
  for answer in 'not json' '{}' '{"private":"false"}' ''; do
    export ANSWER=$answer PRIVACY_JUDGE='printf "%s" "$ANSWER"'
    lib 'privacy_verdict <<<text'
    [ "$status" -eq 1 ] || { echo "passed: '$answer'"; false; }
    [[ "$output" == *"could not be"* ]]
  done
}

@test "judge: the model's answer is read out of its reply, code fence and all" {
  stub claude 'cat >/dev/null; jq -nc --arg r "$(printf "\`\`\`json\n{\"private\":false}\n\`\`\`")" "{result: \$r}"'
  lib 'judge <<<text'
  [ "$status" -eq 0 ]
  [ "$output" = '{"private":false}' ]
}

@test "judge: fails with no claude installed" {
  without claude
  PATH="$WITHOUT" lib 'judge <<<text'
  [ "$status" -eq 1 ]
}

@test "judge: fails, asking nobody, once the caller's deadline has passed" {
  export PRIVACY_JUDGE='echo asked'
  lib 'PRIVACY_DEADLINE=$SECONDS; judge <<<text'
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "is_public: GitHub's own answer decides, and is kept" {
  stub curl 'printf "{\"private\":false}\n200"'
  lib 'is_public o r'
  [ "$status" -eq 0 ]
  [ "$(cat "$CACHE")" = public ]
  stub curl 'printf "{\"private\":true}\n200"'
  lib 'is_public o r'
  [ "$status" -eq 0 ]
  lib 'forget_visibility o r; is_public o r'
  [ "$status" -eq 1 ]
}

@test "is_public: a repo GitHub hides is private, and stays so without asking again" {
  stub curl 'printf "{}\n404"'
  lib 'is_public o r'
  [ "$status" -eq 1 ]
  stub curl 'printf "{\"private\":false}\n200"'
  rm "$TMP/curl.calls"
  lib 'is_public o r'
  [ "$status" -eq 1 ]
  [ ! -e "$TMP/curl.calls" ]
}

@test "is_public: when curl times out, gh's credentials answer" {
  stub curl 'exit 28'
  stub gh 'echo private'
  # gh is asked only under a time limit, which stock macOS has no command for.
  command -v timeout || command -v gtimeout || skip "no timeout command"
  lib 'is_public o r'
  [ "$status" -eq 1 ]
  [ "$(cat "$CACHE")" = private ]
}

@test "is_public: when curl times out and gh is not installed, it counts as public" {
  stub curl 'exit 28'
  without gh
  PATH="$WITHOUT" lib 'is_public o r'
  [ "$status" -eq 0 ]
  [ ! -e "$CACHE" ]
  [ -e "$CACHE.failed" ]
}

@test "is_public: a gh answer that is neither public nor private is no answer" {
  stub curl 'exit 28'
  stub gh 'echo internal'
  lib 'is_public o r'
  [ "$status" -eq 0 ]
  [ ! -e "$CACHE" ]
  [ -e "$CACHE.failed" ]
}

@test "owner_repo: every spelling of a GitHub remote names the same repo" {
  local url
  for url in git@github.com:Owner/Repo.git ssh://git@github.com/owner/repo \
    ssh://git@github.com:22/owner/repo.git https://github.com/owner/repo.git \
    https://user@www.github.com/owner/repo/; do
    lib "owner_repo '$url'"
    [ "$output" = "owner repo" ] || { echo "$url: $output"; false; }
  done
}

@test "owner_repo: a remote on another host names no GitHub repo" {
  local url
  for url in git@example.com:owner/repo.git https://notgithub.com/owner/repo /srv/git/repo; do
    lib "owner_repo '$url'"
    [ "$status" -eq 0 ]
    [ -z "$output" ] || { echo "$url: $output"; false; }
  done
}
