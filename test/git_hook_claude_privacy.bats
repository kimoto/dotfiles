#!/usr/bin/env bats

# Tests for bin/git_hook_claude_privacy.sh: when Claude Code commits to or
# pushes to a public repo, git runs the privacy review in that repo, whatever
# the command looked like. The model is replaced by PRIVACY_JUDGE, which flags
# the word "secretword".

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/git_fixture_helpers.sh"
  isolate_git_env
  HOOK="$REPO_ROOT/bin/git_hook_claude_privacy.sh"
  TMP="$(mktemp -d)"
  export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" CLAUDECODE=1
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
  export ASKED="$TMP/asked"
  export PRIVACY_JUDGE='tee "$ASKED" | grep -q secretword &&
    echo "{\"private\":true,\"quotes\":[\"secretword\"],\"why\":\"names a relative\"}" ||
    echo "{\"private\":false}"'
}

teardown() {
  rm -rf "$TMP"
}

visibility() {
  printf '%s\n' "$3" >"$XDG_STATE_HOME/public-privacy-check/$1%$2"
}

# mkrepo <owner/repo>: a repo whose origin is that GitHub repo, one commit in,
# with the hook registered the way .gitconfig registers it.
mkrepo() {
  REPO="$TMP/$(basename "$1")"
  git init -q "$REPO"
  git -C "$REPO" remote add origin "https://github.com/$1.git"
  git -C "$REPO" config user.name t
  git -C "$REPO" config user.email t@example.com
  git -C "$REPO" commit -q --allow-empty -m init
  git -C "$REPO" config hook.claude-privacy-commit.event commit-msg
  git -C "$REPO" config hook.claude-privacy-commit.command "\"$HOOK\" commit-msg"
}

config_hooks_or_skip() {
  v=$(git --version | sed -nE 's/^git version ([0-9]+)\.([0-9]+).*/\1 \2/p')
  read -r maj min <<<"$v"
  { [ "$maj" -gt 2 ] || { [ "$maj" -eq 2 ] && [ "$min" -ge 54 ]; }; } || skip "git $maj.$min has no config hooks"
}

# commit <dir> <message>: a real commit, with the hook isolate_git_env turned off back on.
commit() {
  run git -C "$1" -c hook.claude-privacy-commit.enabled=true commit -q --allow-empty -m "$2"
}

# pre_push <url> <local-sha> <remote-sha>: the hook as git runs it before a
# push of one ref to <url>, from $REPO.
pre_push() {
  run bash -c 'cd "$1" && printf "refs/heads/x %s refs/heads/x %s\n" "$4" "$5" | "$2" pre-push origin "$3"' \
    _ "$REPO" "$HOOK" "$@"
}

ZERO=0000000000000000000000000000000000000000

@test "commit: git refuses a public repo's commit that gives away private life" {
  config_hooks_or_skip
  mkrepo o/pub
  visibility o pub public
  commit "$REPO" "about the secretword"
  [ "$status" -ne 0 ]
  [[ "$output" == *'"secretword"'* ]]
  [ "$(git -C "$REPO" rev-list --count HEAD)" = 1 ]
  commit "$REPO" "fix: a typo"
  [ "$status" -eq 0 ]
}

@test "commit: the staged change is read, not only the message" {
  config_hooks_or_skip
  mkrepo o/pub
  visibility o pub public
  printf 'secretword\n' >"$REPO/a.txt"
  git -C "$REPO" add a.txt
  commit "$REPO" "add a"
  [ "$status" -ne 0 ]
  grep -q "change to commit" "$ASKED"
}

@test "commit: a merge is judged by its message, not by the change others wrote" {
  config_hooks_or_skip
  mkrepo o/pub
  visibility o pub public
  git -C "$REPO" switch -q -c theirs
  printf 'secretword\n' >"$REPO/a.txt"
  git -C "$REPO" add a.txt
  git -C "$REPO" commit -q -m "add a"
  git -C "$REPO" switch -q -
  git -C "$REPO" commit -q --allow-empty -m "ours"
  run git -C "$REPO" -c hook.claude-privacy-commit.enabled=true merge -q --no-edit -m "merge theirs" theirs
  [ "$status" -eq 0 ]
  ! grep -q "change to commit" "$ASKED"
}

@test "commit: a private repo, or a commit not made by Claude Code, never asks" {
  config_hooks_or_skip
  mkrepo o/priv
  visibility o priv private
  commit "$REPO" "about the secretword"
  [ "$status" -eq 0 ]
  [ ! -e "$ASKED" ]
  mkrepo o/pub
  visibility o pub public
  CLAUDECODE='' commit "$REPO" "about the secretword"
  [ "$status" -eq 0 ]
  [ ! -e "$ASKED" ]
}

@test "commit: the repo git is in decides, however the command got there" {
  config_hooks_or_skip
  mkrepo o/pub
  visibility o pub public
  pub=$REPO
  mkrepo o/priv
  visibility o priv private
  on='-c hook.claude-privacy-commit.enabled=true'
  run bash -c "cd \"\$1\" && pushd \"\$2\" >/dev/null && git $on commit -q --allow-empty -m 'the secretword'" \
    _ "$REPO" "$pub"
  [ "$status" -ne 0 ]
  run bash -c "cd \"\$1\" && { cd \"\$2\"; git $on commit -q --allow-empty -m 'the secretword'; }" _ "$pub" "$REPO"
  [ "$status" -eq 0 ]
}

@test "push: the commits that would reach a public remote are read" {
  mkrepo o/priv
  visibility o pub public
  printf 'secretword\n' >"$REPO/a.txt"
  git -C "$REPO" add a.txt
  git -C "$REPO" commit -q -m "add a"
  pre_push https://github.com/o/pub.git "$(git -C "$REPO" rev-parse HEAD)" "$ZERO"
  [ "$status" -ne 0 ]
  grep -q "commits to push" "$ASKED"
}

@test "commit-msg skips git's # comment lines; push reads a message's - list items" {
  mkrepo o/pub
  visibility o pub public
  printf 'fix: a typo\n# secretword in the template git adds\n' >"$TMP/msg"
  run bash -c 'cd "$1" && "$2" commit-msg "$3"' _ "$REPO" "$HOOK" "$TMP/msg"
  [ "$status" -eq 0 ]
  git -C "$REPO" commit -q --allow-empty -m "fix: a typo" -m "- the secretword"
  pre_push https://github.com/o/pub.git "$(git -C "$REPO" rev-parse HEAD)" "$ZERO"
  [ "$status" -ne 0 ]
}

@test "push: a commit commit-msg already passed is not judged again; a changed one is" {
  mkrepo o/pub
  visibility o pub public
  printf 'a\n' >"$REPO/a.txt"
  git -C "$REPO" add a.txt
  printf 'add a\n\n# the template git adds\n' >"$TMP/msg"
  run bash -c 'cd "$1" && "$2" commit-msg "$3"' _ "$REPO" "$HOOK" "$TMP/msg"
  [ "$status" -eq 0 ]
  git -C "$REPO" commit -q -F "$TMP/msg" --cleanup=strip
  base=$(git -C "$REPO" rev-parse HEAD~1)
  rm "$ASKED"
  pre_push https://github.com/o/pub.git "$(git -C "$REPO" rev-parse HEAD)" "$base"
  [ "$status" -eq 0 ]
  [ ! -e "$ASKED" ]
  # Same tree, another message: never reviewed, so it is read.
  git -C "$REPO" commit -q --amend -m "add the secretword"
  pre_push https://github.com/o/pub.git "$(git -C "$REPO" rev-parse HEAD)" "$base"
  [ "$status" -ne 0 ]
  # Two commits, one reviewed: only the other one reaches the judge.
  git -C "$REPO" commit -q --amend -F "$TMP/msg" --cleanup=strip
  git -C "$REPO" commit -q --allow-empty -m "fix: a typo"
  pre_push https://github.com/o/pub.git "$(git -C "$REPO" rev-parse HEAD)" "$base"
  [ "$status" -eq 0 ]
  grep -q "fix: a typo" "$ASKED"
  ! grep -q "add a" "$ASKED"
}

@test "push: what a merge itself wrote, resolving a conflict, is read" {
  mkrepo o/priv
  visibility o pub public
  printf 'base\n' >"$REPO/a.txt"
  git -C "$REPO" add a.txt
  git -C "$REPO" commit -q -m base
  git -C "$REPO" switch -q -c theirs
  printf 'theirs\n' >"$REPO/a.txt"
  git -C "$REPO" commit -q -am theirs
  git -C "$REPO" switch -q -
  printf 'ours\n' >"$REPO/a.txt"
  git -C "$REPO" commit -q -am ours
  git -C "$REPO" merge -q theirs >/dev/null 2>&1 || true
  printf 'the secretword\n' >"$REPO/a.txt"
  git -C "$REPO" commit -q -am "merge theirs"
  pre_push https://github.com/o/pub.git "$(git -C "$REPO" rev-parse HEAD)" "$ZERO"
  [ "$status" -ne 0 ]
  grep -q "the secretword" "$ASKED"
}

@test "push: every spelling git accepts for a public GitHub URL is recognised" {
  mkrepo o/priv
  visibility o pub public
  git -C "$REPO" commit -q --allow-empty -m "the secretword"
  head=$(git -C "$REPO" rev-parse HEAD)
  for url in http://github.com/o/pub https://GitHub.com/O/Pub.git/ ssh://git@github.com:22/o/pub.git \
    git@github.com:o/pub.git https://www.github.com/o/pub git://github.com/o/pub; do
    pre_push "$url" "$head" "$ZERO"
    [ "$status" -ne 0 ] || { echo "passed: $url"; false; }
  done
}

@test "push: a force push over a remote tip this clone lacks is still read" {
  mkrepo o/priv
  visibility o pub public
  git -C "$REPO" commit -q --allow-empty -m "the secretword"
  pre_push https://github.com/o/pub.git "$(git -C "$REPO" rev-parse HEAD)" 1234567890123456789012345678901234567890
  [ "$status" -ne 0 ]
}

@test "push: an annotated tag's message is read, also one behind another tag" {
  mkrepo o/pub
  visibility o pub public
  # The commit is on the remote already: only the tag is new.
  git -C "$REPO" update-ref refs/remotes/origin/main HEAD
  git -C "$REPO" tag -a -m 'about the secretword' v1
  git -C "$REPO" tag -a -m note v2 v1
  git -C "$REPO" tag -a -m 'fix: a typo' v3
  for t in v1 v2; do
    rm -f "$ASKED"
    pre_push https://github.com/o/pub.git "$(git -C "$REPO" rev-parse "$t")" "$ZERO"
    [ "$status" -ne 0 ] || { echo "passed: $t"; false; }
    grep -q "tags to push" "$ASKED"
  done
  pre_push https://github.com/o/pub.git "$(git -C "$REPO" rev-parse v3)" "$ZERO"
  [ "$status" -eq 0 ]
  grep -q "fix: a typo" "$ASKED"
}

# tag_at <epoch> <name> <message>: an annotated tag made at that time.
tag_at() {
  GIT_COMMITTER_DATE="$1 +0000" git -C "$REPO" tag -a -m "$3" "$2"
}

@test "push: long tag messages and long commits do not hide each other" {
  mkrepo o/pub
  visibility o pub public
  base=$(git -C "$REPO" rev-parse HEAD)
  long=$(head -c 90000 /dev/zero | tr '\0' a)
  git -C "$REPO" commit -q --allow-empty -m "about the secretword"
  git -C "$REPO" tag -a -F - v1 <<<"$long"
  pre_push https://github.com/o/pub.git "$(git -C "$REPO" rev-parse v1)" "$base"
  [ "$status" -ne 0 ]
  [[ "$output" == *'"secretword"'* ]]
  git -C "$REPO" commit -q --amend --allow-empty -F - <<<"$long"
  git -C "$REPO" tag -a -m 'about the secretword' v2
  pre_push https://github.com/o/pub.git "$(git -C "$REPO" rev-parse v2)" "$base"
  [ "$status" -ne 0 ]
  [[ "$output" == *'"secretword"'* ]]
}

@test "push: tags are read newest first, each with its own name" {
  mkrepo o/pub
  visibility o pub public
  git -C "$REPO" update-ref refs/remotes/origin/main HEAD
  tag_at 1700000000 older one
  tag_at 1800000000 newer two
  tag_at 1750000000 middle three
  run bash -c 'cd "$1" && git for-each-ref --format="%(refname) %(objectname) %(refname) $3" refs/tags/ |
    "$2" pre-push origin https://github.com/o/pub.git' _ "$REPO" "$HOOK" "$ZERO"
  [ "$status" -eq 0 ]
  [ "$(grep '^tag ' "$ASKED" | tr '\n' ' ')" = "tag newer tag middle tag older " ]
}

@test "push: no number of tags keeps one from being read" {
  mkrepo o/pub
  head=$(git -C "$REPO" rev-parse HEAD)
  # The library, not the hook, which reads the commits of each ref in turn.
  run bash -c 'cd "$1" && . "$2/claude_privacy_lib.sh" && for i in {1..101}; do
    printf "object %s\ntype commit\ntag v%s\ntagger t <t@e> %s +0000\n\nnote %s\n" "$3" "$i" \
      "$((1700000000 + i))" "$i" |
      git hash-object -t tag -w --stdin
  done | tag_messages' _ "$REPO" "$REPO_ROOT/bin" "$head"
  [ "$status" -eq 0 ]
  [ "$(grep -c '^tag ' <<<"$output")" -eq 101 ]
  [ "${lines[0]}" = "tag v101" ]
  [ "${lines[${#lines[@]} - 1]}" = "note 1" ]
}

@test "push: a private remote, or only a branch deletion, never asks" {
  mkrepo o/pub
  visibility o pub public
  visibility o priv private
  head=$(git -C "$REPO" rev-parse HEAD)
  pre_push https://github.com/o/priv.git "$head" "$ZERO"
  [ "$status" -eq 0 ]
  pre_push https://github.com/o/pub.git "$ZERO" "$head"
  [ "$status" -eq 0 ]
  [ ! -e "$ASKED" ]
}

@test "run through ~/bin's link, it still finds its library where readlink has no -f" {
  mkrepo o/priv
  visibility o pub public
  git -C "$REPO" commit -q --allow-empty -m "the secretword"
  mkdir -p "$HOME/bin" "$TMP/oldbsd"
  ln -s "$HOOK" "$HOME/bin/git_hook_claude_privacy.sh"
  real=$(command -v readlink)
  printf '#!/bin/sh\n[ "$1" = -f ] && exit 1\nexec %s "$@"\n' "$real" >"$TMP/oldbsd/readlink"
  chmod +x "$TMP/oldbsd/readlink"
  HOOK="$HOME/bin/git_hook_claude_privacy.sh" PATH="$TMP/oldbsd:$PATH" \
    pre_push https://github.com/o/pub.git "$(git -C "$REPO" rev-parse HEAD)" "$ZERO"
  [ "$status" -ne 0 ]
}

@test "the .gitconfig entries run it on commit-msg and pre-push, guarded for a missing ~/bin" {
  for name in commit:commit-msg push:pre-push; do
    cmd=$(git config -f "$REPO_ROOT/.gitconfig" "hook.claude-privacy-${name%%:*}.command")
    [[ "$cmd" == *"git_hook_claude_privacy.sh\" ${name#*:}" ]]
    [ "$(git config -f "$REPO_ROOT/.gitconfig" "hook.claude-privacy-${name%%:*}.event")" = "${name#*:}" ]
    run sh -c "$cmd"
    [ "$status" -eq 0 ]
  done
}
