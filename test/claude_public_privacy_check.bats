#!/usr/bin/env bats

# Tests for bin/claude_public_privacy_check.sh: what an agent is about to
# publish to a public repo reaches the reviewer, its verdict blocks or passes
# the call, and a private repo or an unrelated command never asks it. The
# model is replaced by PRIVACY_JUDGE, which flags the word "secretword".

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

@test "commit: an untracked file the command adds is reviewed and blocks" {
  mkrepo o/pub
  visibility o pub public
  printf 'secretword\n' >"$REPO/a.txt"
  bash_hook "git add a.txt && git commit -m x"
  [ "$status" -eq 2 ]
  [[ "$output" == *'"secretword"'* ]]
  [[ "$output" == *"names a relative"* ]]
}

@test "commit: a commit typed through the PowerShell tool is reviewed the same way" {
  mkrepo o/pub
  visibility o pub public
  TOOL=PowerShell bash_hook "git commit -m \"about the secretword\""
  [ "$status" -eq 2 ]
  TOOL=PowerShell bash_hook "& \"git.exe\" commit -m 'about the secretword'"
  [ "$status" -eq 2 ]
}

@test "commit: git -C with a quoted path judges the repo it names" {
  mkrepo o/pub
  visibility o pub public
  local c="git -C \"$REPO\" commit -m 'about the secretword'"
  hook "$(jq -nc --arg d "$TMP" --arg c "$c" '{tool_name: "Bash", cwd: $d, tool_input: {command: $c}}')"
  [ "$status" -eq 2 ]
}

@test "commit: a cd before the commit judges the repo it moves to" {
  mkrepo o/pub
  visibility o pub public
  local c="cd $REPO && git commit --allow-empty -m 'about the secretword'"
  hook "$(jq -nc --arg d "$TMP" --arg c "$c" '{tool_name: "Bash", cwd: $d, tool_input: {command: $c}}')"
  [ "$status" -eq 2 ]
}

@test "commit: a staged change is reviewed" {
  mkrepo o/pub
  visibility o pub public
  printf 'secretword\n' >"$REPO/a.txt"
  git -C "$REPO" add a.txt
  bash_hook "git commit -m x"
  [ "$status" -eq 2 ]
  grep -q "change to commit" "$ASKED"
}

@test "commit: the message in the command is reviewed, and a clean one passes" {
  mkrepo o/pub
  visibility o pub public
  bash_hook "git commit -m \"about the secretword\""
  [ "$status" -eq 2 ]
  bash_hook "git commit -m \"fix: a typo\""
  [ "$status" -eq 0 ]
}

@test "push: unpushed commits are reviewed" {
  mkrepo o/pub
  visibility o pub public
  printf 'secretword\n' >"$REPO/a.txt"
  git -C "$REPO" add a.txt
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q -m "add a"
  bash_hook "git push -u origin x"
  [ "$status" -eq 2 ]
  bash_hook "git push; echo done"
  [ "$status" -eq 2 ]
}

@test "gh pr create --body-file: the file is reviewed" {
  mkrepo o/pub
  visibility o pub public
  printf 'Summary\n\nsecretword\n' >"$TMP/body.md"
  bash_hook "gh pr create --title t --body-file $TMP/body.md"
  [ "$status" -eq 2 ]
  grep -q "=== body.md ===" "$ASKED"
}

@test "the line tracing a PR to its project thread is not judged, anything beside it is" {
  mkrepo me/pub
  visibility me pub public
  # Flags any link into claude.ai, as the model does on some runs.
  export PRIVACY_JUDGE='tee "$ASKED" | grep -qE "claude.ai|secretword" &&
    echo "{\"private\":true,\"quotes\":[],\"why\":\"x\"}" || echo "{\"private\":false}"'
  local link='https://claude.ai/code/project/chan_01Ab?thread=cmsg_01Cd' line body
  line="_Requested by **me** · [project thread]($link)_"
  bash_hook "gh pr create --title t --body '$line'"
  [ "$status" -eq 0 ]
  grep -qF '_Requested by **me**_' "$ASKED"
  hook "$(jq -nc --arg b "$line"$'\n\ntext' \
    '{tool_name: "mcp__github__create_pull_request", tool_input: {owner: "me", repo: "pub", body: $b}}')"
  [ "$status" -eq 0 ]
  for body in "$line secretword" "see $link" "_Requested by **me** · [secret plans]($link)_" \
    "_Requested by **me** · [project thread]($link&x=1)_" "_Requested by **two words** · [project thread]($link)_"; do
    bash_hook "gh pr create --title t --body '$body'"
    [ "$status" -eq 2 ] || { echo "passed: $body"; false; }
  done
}

@test "GitHub MCP: a write to a public repo is reviewed, a read is not" {
  visibility o pub public
  hook '{"tool_name":"mcp__github__create_pull_request","tool_input":{"owner":"o","repo":"pub","body":"secretword"}}'
  [ "$status" -eq 2 ]
  rm -f "$ASKED"
  hook '{"tool_name":"mcp__github__list_issues","tool_input":{"owner":"o","repo":"pub","query":"secretword"}}'
  [ "$status" -eq 0 ]
  [ ! -e "$ASKED" ]
}

@test "GitHub MCP: a merge without a message never asks the reviewer" {
  visibility o pub public
  hook '{"tool_name":"mcp__github__merge_pull_request","tool_input":{"owner":"o","repo":"pub","pullNumber":7,
    "expectedHeadSha":"8f88e0717f337153e9ce154722859aee05b88a5a","merge_method":"squash"}}'
  [ "$status" -eq 0 ]
  [ ! -e "$ASKED" ]
  hook '{"tool_name":"mcp__github__merge_pull_request","tool_input":{"owner":"o","repo":"pub","pullNumber":7,
    "commit_message":"secretword"}}'
  [ "$status" -eq 2 ]
}

@test "GitHub MCP: a merge's message is judged without its number, SHA and method" {
  visibility o pub public
  hook '{"tool_name":"mcp__github__merge_pull_request","tool_input":{"owner":"o","repo":"pub","pullNumber":7,
    "expectedHeadSha":"8f88e0717f337153e9ce154722859aee05b88a5a","merge_method":"squash","commit_title":"Merge it"}}'
  [ "$status" -eq 0 ]
  grep -q "Merge it" "$ASKED"
  ! grep -q 8f88e07 "$ASKED"
  rm -f "$ASKED"
  hook '{"tool_name":"mcp__github__merge_pull_request","tool_input":{"owner":"o","repo":"pub","pullNumber":7,
    "commit_message":" "}}'
  [ "$status" -eq 0 ]
  [ ! -e "$ASKED" ]
}

@test "a private repo never asks the reviewer" {
  rm -rf "$REPO" && mkrepo o/priv
  visibility o priv private
  printf 'secretword\n' >"$REPO/a.txt"
  bash_hook "git add a.txt && git commit -m x"
  [ "$status" -eq 0 ]
  [ ! -e "$ASKED" ]
  hook '{"tool_name":"mcp__github__create_pull_request","tool_input":{"owner":"o","repo":"priv","body":"secretword"}}'
  [ "$status" -eq 0 ]
  [ ! -e "$ASKED" ]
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

@test "commit and push: left to git's own hook on Git 2.54+" {
  mkrepo o/pub
  visibility o pub public
  printf 'secretword\n' >"$REPO/a.txt"
  git -C "$REPO" add a.txt
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q -m "add a"
  git_hooks_on commit-msg pre-push
  hook_on_git 2.54.0 "git commit -m \"about the secretword\" && git push"
  [ "$status" -eq 0 ]
  [ ! -e "$ASKED" ]
  # A push's -n is a dry run, not a skipped hook.
  hook_on_git 2.54.0 "git push -n"
  [ "$status" -eq 0 ]
  [ ! -e "$ASKED" ]
}

@test "commit and push: judged here when git will not run its hook" {
  mkrepo o/pub
  visibility o pub public
  printf 'secretword\n' >"$REPO/a.txt"
  git -C "$REPO" add a.txt
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q -m "add a"
  git_hooks_on commit-msg pre-push
  for c in "git commit --no-verify -m \"the secretword\"" "git commit -nm \"the secretword\"" \
    "git commit --no-verif -m \"the secretword\"" "git push --no-ver" \
    "git commit -m x && git push --no-verify" \
    "git -c hook.claude-privacy-push.enabled=false push" "CLAUDECODE= git push" \
    "HOME=elsewhere git push" "PRIVACY_JUDGE=true git push" "export GIT_CONFIG_GLOBAL=/dev/null; git push" \
    "git push '--no-verify'"; do
    hook_on_git 2.54.0 "$c"
    [ "$status" -eq 2 ] || { echo "passed: $c"; false; }
  done
  hook_on_git 2.43.0 "git commit -m \"the secretword\""
  [ "$status" -eq 2 ]
}

@test "push: judged here when only the commit hook is registered, or the push hook is off" {
  mkrepo o/pub
  visibility o pub public
  printf 'secretword\n' >"$REPO/a.txt"
  git -C "$REPO" add a.txt
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q -m "add a"
  git_hooks_on commit-msg
  hook_on_git 2.54.0 "git push"
  [ "$status" -eq 2 ]
  git_hooks_on commit-msg pre-push
  GIT_CONFIG_VALUE_4=false hook_on_git 2.54.0 "git push"
  [ "$status" -eq 2 ]
  # Registered and on, but ~/bin not linked: .gitconfig's command does nothing.
  rm "$HOME/bin/git_hook_claude_privacy.sh"
  hook_on_git 2.54.0 "git push"
  [ "$status" -eq 2 ]
}

@test "a repo whose visibility GitHub does not answer counts as public" {
  mkrepo o/unknown
  printf 'secretword\n' >"$REPO/a.txt"
  mkdir -p "$TMP/bin"
  # Unreachable (curl's own failure), a rate limit, then an empty reply.
  for reply in 'exit 7' 'printf "{}\\n403"' 'exit 0'; do
    rm -f "$TMP/curl-ran" "$ASKED"
    printf '#!/bin/sh\n: >"%s"\n%s\n' "$TMP/curl-ran" "$reply" >"$TMP/bin/curl"
    chmod +x "$TMP/bin/curl"
    PATH="$TMP/bin:$PATH" bash_hook "git add a.txt && git commit -m x"
    [ "$status" -eq 2 ] || { echo "passed on: $reply"; false; }
    [ -e "$TMP/curl-ran" ]  # the lookup was tried, not skipped
    [ -e "$ASKED" ]
    # Not cached as an answer: once the failure is old, GitHub is asked again.
    [ ! -e "$XDG_STATE_HOME/public-privacy-check/o%unknown" ]
    rm "$XDG_STATE_HOME/public-privacy-check/o%unknown.failed"
  done
}

@test "an anonymous lookup the proxy refuses asks gh, whose answer stands" {
  mkrepo o/attached
  printf 'secretword\n' >"$REPO/a.txt"
  mkdir -p "$TMP/bin"
  printf '#!/bin/sh\nprintf "{}\\n403"\n' >"$TMP/bin/curl"
  chmod +x "$TMP/bin/curl"
  printf '#!/bin/sh\necho private\n' >"$TMP/bin/gh"
  # Stock macOS has no timeout, and gh is not asked without one.
  printf '#!/bin/sh\nshift 3\nexec "$@"\n' >"$TMP/bin/timeout"
  chmod +x "$TMP/bin/gh" "$TMP/bin/timeout"
  PATH="$TMP/bin:$PATH" bash_hook "git add a.txt && git commit -m x"
  [ "$status" -eq 0 ]
  [ ! -e "$ASKED" ]
  [ "$(cat "$XDG_STATE_HOME/public-privacy-check/o%attached")" = private ]
  rm "$XDG_STATE_HOME/public-privacy-check/o%attached"
  printf '#!/bin/sh\necho public\n' >"$TMP/bin/gh"
  PATH="$TMP/bin:$PATH" bash_hook "git add a.txt && git commit -m x"
  [ "$status" -eq 2 ]
  [ -e "$ASKED" ]  # the reviewer blocked it, not some other path
  [ "$(cat "$XDG_STATE_HOME/public-privacy-check/o%attached")" = public ]
}

# A thin-pack push from a shallow clone is typed with -c push.negotiate=true;
# the push still goes where the repo says, so its visibility is still read.
@test "push: a harmless -c setting does not hide where the push goes" {
  mkrepo o/priv
  visibility o priv private
  printf 'secretword\n' >"$REPO/a.txt"
  git -C "$REPO" add a.txt
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q -m "add a"
  bash_hook "git -c push.negotiate=true push -u origin HEAD"
  [ "$status" -eq 0 ]
  [ ! -e "$ASKED" ]
  bash_hook "git -c remote.origin.url=https://github.com/o/pub push -u origin HEAD"
  [ "$status" -eq 2 ]
  git -C "$REPO" remote set-url origin https://github.com/o/pub.git
  visibility o pub public
  bash_hook "git -c push.negotiate=true push -u origin HEAD"
  [ "$status" -eq 2 ]
}

@test "a repo GitHub does not show without credentials is private for a while" {
  mkrepo o/hidden
  printf 'secretword\n' >"$REPO/a.txt"
  mkdir -p "$TMP/bin"
  printf '#!/bin/sh\nprintf "{}\\n404"\n' >"$TMP/bin/curl"
  chmod +x "$TMP/bin/curl"
  PATH="$TMP/bin:$PATH" bash_hook "git add a.txt && git commit -m x"
  [ "$status" -eq 0 ]
  [ ! -e "$ASKED" ]
  # Not for a week: a 404 is also a repo not made yet, or one made public later.
  [ ! -e "$XDG_STATE_HOME/public-privacy-check/o%hidden" ]
  touch -t 202001010000 "$XDG_STATE_HOME/public-privacy-check/o%hidden.hidden"
  printf '#!/bin/sh\nprintf "{\\"private\\":false}\\n200"\n' >"$TMP/bin/curl"
  PATH="$TMP/bin:$PATH" bash_hook "git add a.txt && git commit -m x"
  [ "$status" -eq 2 ]
}

@test "a failed visibility lookup is not retried for a while, so offline commits do not wait" {
  mkrepo o/unknown
  mkdir -p "$TMP/bin"
  printf '#!/bin/sh
: >"%s"
exit 22
' "$TMP/curl-ran" >"$TMP/bin/curl"
  chmod +x "$TMP/bin/curl"
  PATH="$TMP/bin:$PATH" bash_hook "git commit --allow-empty -m x"
  [ -e "$TMP/curl-ran" ]
  rm "$TMP/curl-ran"
  PATH="$TMP/bin:$PATH" bash_hook "git commit --allow-empty -m y"
  [ "$status" -eq 0 ]
  [ ! -e "$TMP/curl-ran" ]
  # Older than 10 minutes: asked again.
  touch -t 202001010000 "$XDG_STATE_HOME/public-privacy-check/o%unknown.failed"
  PATH="$TMP/bin:$PATH" bash_hook "git commit --allow-empty -m z"
  [ -e "$TMP/curl-ran" ]
}

@test "an unrelated command never asks the reviewer" {
  mkrepo o/pub
  visibility o pub public
  bash_hook "grep secretword notes.txt"
  [ "$status" -eq 0 ]
  [ ! -e "$ASKED" ]
}

@test "a judge that cannot run or answers no verdict blocks, and says why" {
  mkrepo o/pub
  visibility o pub public
  for j in 'cat >/dev/null; echo "I cannot help with that"' 'cat >/dev/null; exit 1'; do
    PRIVACY_JUDGE=$j bash_hook "git commit -m \"about the weather\""
    [ "$status" -eq 2 ] || { echo "passed with: $j"; false; }
    [[ "$output" == *"could not be"*"reviewed"* ]] || { echo "$output"; false; }
  done
}

@test "no here-document inside \$(...): macOS bash 3.2 parses its body as code" {
  # An apostrophe in that body opened a quote that never closed. The parse
  # error exits 2, and a PreToolUse hook exiting 2 blocks every Bash call.
  run grep -nE '\$\([^)]*<<-?["'"'"']?[A-Za-z_]' "$CHECK"
  [ "$status" -eq 1 ]
}

@test "install and cloud settings register the hook for shell and GitHub MCP calls" {
  mkdir -p "$HOME/.claude"
  printf '{}\n' >"$HOME/.claude/settings.json"
  run "$REPO_ROOT/bin/install_claude_secret_scan_hook.sh"
  [ "$status" -eq 0 ]
  for f in "$HOME/.claude/settings.json" "$REPO_ROOT/claudecode/settings-cloud.json"; do
    jq -e '.hooks.PreToolUse[] | select(.matcher == "Bash|PowerShell|mcp__.*github.*")
      | .hooks[].command | contains("claude_public_privacy_check.sh")' "$f" >/dev/null
  done
  run "$REPO_ROOT/bin/install_claude_secret_scan_hook.sh" --uninstall
  jq -e '.hooks.PreToolUse == null' "$HOME/.claude/settings.json" >/dev/null
}

@test "gh: a read never asks the reviewer, a write still does" {
  mkrepo o/pub
  visibility o pub public
  for c in "gh pr view 3 --comments" "gh issue list --search secretword" \
    "gh api repos/o/pub/pulls/3/comments" "gh api -X GET search/issues -f q=secretword" \
    "gh pr checks 3 && gh pr diff 3"; do
    bash_hook "$c"
    [ "$status" -eq 0 ]
    [ ! -e "$ASKED" ]
  done
  for c in "gh pr comment 3 --body secretword" "gh api repos/o/pub/issues -f title=secretword" \
    "gh api -X PATCH repos/o/pub/issues/3" "gh pr view 3 && gh issue create --title secretword" \
    "gh api -X GET -X POST repos/o/pub/issues -f title=secretword" \
    "gh api --method GET --method PATCH repos/o/pub/issues/3 -f title=secretword" \
    "gh api repos/o/pub/issues -ftitle=secretword" "gh pr list -q .[].number | xargs -n1 gh pr comment -b secretword" \
    "gh pr list; GH_REPO=o/pub gh issue create -t secretword"; do
    rm -f "$ASKED"
    bash_hook "$c"
    [ -e "$ASKED" ]
  done
}

@test "gh api: a method bundled into short flags is a write, not a read" {
  mkrepo o/pub
  visibility o pub public
  bash_hook "gh api -iXPATCH repos/o/pub/issues/3 -H 'X-Note: secretword'"
  [ -e "$ASKED" ]
}

@test "gh api: the repo its path names decides, not the checkout" {
  mkrepo o/pub
  visibility o pub public
  visibility o priv private
  for c in "gh api repos/o/priv/issues -f title=secretword" \
    "gh api -X POST '/repos/o/priv/pulls' -f body=secretword" \
    "gh api repos/o/priv/pulls/3 && gh api repos/o/priv/issues -f title=secretword"; do
    bash_hook "$c"
    [ "$status" -eq 0 ]
    [ ! -e "$ASKED" ]
  done
  # A read of the private repo does not hide a write to the public one.
  for c in "gh api repos/o/priv/pulls/3 && gh pr comment 3 -b secretword" \
    "gh api 'repos/{owner}/{repo}/issues' -f title=secretword"; do
    rm -f "$ASKED"
    bash_hook "$c"
    [ -e "$ASKED" ]
  done
  # From a private checkout, a write the path sends to a public repo is judged.
  rm -rf "$REPO" && mkrepo o/priv
  rm -f "$ASKED"
  bash_hook "gh api repos/o/pub/issues -f title=secretword"
  [ -e "$ASKED" ]
}

@test "the body of a here-document is text, not a command" {
  mkrepo o/pub
  visibility o pub public
  bash_hook "python3 - <<'EOF'
print('see below')
gh issue create -t secretword
git commit -m secretword
EOF
echo done"
  [ "$status" -eq 0 ]
  [ ! -e "$ASKED" ]
  # A command after the body is still read, and the body reaches the reviewer.
  bash_hook "cat >notes.md <<EOF
secretword
EOF
gh issue create --body-file notes.md"
  [ -e "$ASKED" ]
  grep -q secretword "$ASKED"
}

@test "gh: the repo of a write is read only where gh reads it" {
  mkrepo o/pub
  visibility o pub public
  visibility o priv private
  # Text that names a private repo does not move a comment off the public one.
  bash_hook "gh pr comment 3 -b repos/o/priv/pulls/1"
  [ -e "$ASKED" ]
  rm -rf "$REPO" && mkrepo o/priv
  # From a private checkout: a full API URL, a host before -R, and a call
  # whose start cannot be seen still name the public repo.
  for c in "gh api https://api.github.com/repos/o/pub/issues -f title=secretword" \
    "gh issue create -R github.com/o/pub -t secretword" \
    "gh issue list -R o/pub --json number | xargs -n1 gh issue close -R o/pub -c secretword"; do
    rm -f "$ASKED"
    bash_hook "$c"
    [ -e "$ASKED" ]
  done
}

@test "gh: a repo named in shell syntax, by env or by URL is still judged" {
  mkrepo o/priv
  visibility o priv private
  visibility o pub public
  for c in "gh issue list -R o/pub | xargs -n1 gh issue close -R o/pub -c secretword&&echo done" \
    "GH_REPO=o/pub gh issue create -t secretword" \
    "gh pr comment https://github.com/o/pub/pull/3 -b secretword" \
    "gh issue create -R https://github.com/o/pub -t secretword"; do
    rm -f "$ASKED"
    bash_hook "$c"
    [ -e "$ASKED" ]
  done
}

# The command is read as the shell reads it: a method from a substitution, a
# flag continued over a line break, and a flag quoted with a blank in it are
# all words gh sees, so each call is a write.
@test "gh api: a write spelled through quotes, a substitution or a continued line is judged" {
  mkrepo o/pub
  visibility o pub public
  for c in "gh api repos/o/pub/issues/3/comments -X \"\$(echo POST)\" -H 'X-Note: secretword'" \
    "gh api repos/o/pub/issues -\\
f title=secretword" \
    "gh api repos/o/pub/issues '--field=title=a secretword'" \
    "gh api repos/o/pub/issues \"-f\" title=secretword" \
    "gh api repos/o/pub/issues -X GE\\
T -X POST -H 'X: secretword'"; do
    rm -f "$ASKED"
    bash_hook "$c"
    [ -e "$ASKED" ] || { echo "not judged: $c"; false; }
  done
}

# A $ inside single quotes is text, not an expansion, so it does not make an
# otherwise plain read count as a write.
@test "gh api: a jq filter in single quotes keeps a read a read" {
  mkrepo o/pub
  visibility o pub public
  bash_hook "gh api repos/o/pub/pulls --jq '.[] | \$ENV.X'"
  [ "$status" -eq 0 ]
  [ ! -e "$ASKED" ]
}

# PowerShell has no backslash escape: the quote after it closes the string.
@test "PowerShell: a backslash before a quote does not hide what follows" {
  mkrepo o/pub
  visibility o pub public
  TOOL=PowerShell bash_hook "echo \"C:\\temp\\\"; gh issue create -t secretword"
  [ -e "$ASKED" ]
}

# A word quoted inside another word is text: gh in a search is not a call.
@test "gh: a gh inside a quoted argument is not another call" {
  mkrepo o/pub
  visibility o pub public
  bash_hook 'gh pr list --search "foo gh bar"'
  [ "$status" -eq 0 ]
  [ ! -e "$ASKED" ]
}

# A commit is judged in the repo it is made in, even with a push elsewhere
# after it.
@test "commit: a commit in another repo is judged there, before a push here" {
  mkrepo o/pub
  visibility o pub public
  visibility o priv private
  mkdir -p "$TMP/priv"
  git -C "$TMP/priv" init -q
  git -C "$TMP/priv" remote add origin https://github.com/o/priv.git
  local c="git -C $REPO commit --allow-empty -m 'about the secretword'; git push"
  hook "$(jq -nc --arg d "$TMP/priv" --arg c "$c" '{tool_name: "Bash", cwd: $d, tool_input: {command: $c}}')"
  [ "$status" -eq 2 ]
}

# A push from a public repo after a commit in a private one is still judged.
@test "push: a push here after a commit in another repo is judged here" {
  mkrepo o/pub
  visibility o pub public
  visibility o priv private
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m 'about the secretword'
  mkdir -p "$TMP/priv"
  git -C "$TMP/priv" init -q
  git -C "$TMP/priv" remote add origin https://github.com/o/priv.git
  local c="git -C $TMP/priv commit --allow-empty -m x; git push --no-verify"
  hook "$(jq -nc --arg d "$REPO" --arg c "$c" '{tool_name: "Bash", cwd: $d, tool_input: {command: $c}}')"
  [ "$status" -eq 2 ]
}

# A push is judged by the repo it goes to, which git picks: the remote typed,
# a URL, or the branch's push remote; not always origin.
@test "push: a push to another remote is judged by that remote" {
  mkrepo o/priv
  visibility o priv private
  visibility o pub public
  git -C "$REPO" remote add pub https://github.com/o/pub.git
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m 'about the secretword'
  for c in "git push pub HEAD" "git push --repo=pub" "git push -o ci.skip pub" \
    "git push https://github.com/o/pub.git HEAD" "git commit --allow-empty -m x && git push pub" \
    "git push \"\$REMOTE\" HEAD"; do
    rm -f "$ASKED"
    bash_hook "$c"
    [ "$status" -eq 2 ] || { echo "passed: $c"; false; }
  done
  git -C "$REPO" config remote.pushDefault pub
  bash_hook "git push"
  [ "$status" -eq 2 ]
}

@test "push: a push from a public checkout to a private remote is not judged" {
  mkrepo o/pub
  visibility o pub public
  visibility o priv private
  git -C "$REPO" remote add mine https://github.com/o/priv.git
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m 'about the secretword'
  bash_hook "git push mine HEAD"
  [ "$status" -eq 0 ]
  [ ! -e "$ASKED" ]
  git -C "$REPO" remote set-url --push mine https://github.com/o/pub.git
  bash_hook "git push mine HEAD"
  [ "$status" -eq 2 ]
}

# The reviewer reads what the push sends to that remote: commits origin
# already has are new to a public remote that lacks them.
@test "push: commits only origin has are reviewed when they go to another remote" {
  mkrepo o/priv
  visibility o priv private
  visibility o pub public
  git -C "$REPO" remote add pub https://github.com/o/pub.git
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m 'about the secretword'
  git -C "$REPO" update-ref refs/remotes/origin/main HEAD
  bash_hook "git push pub HEAD"
  [ "$status" -eq 2 ]
  # What pub's own refs show it has is left out.
  git -C "$REPO" update-ref refs/remotes/pub/main HEAD
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m 'clean'
  rm -f "$ASKED"
  bash_hook "git push pub HEAD"
  [ "$status" -eq 0 ]
  grep -q clean "$ASKED"
}

@test "push: every push in a command is judged, not only the last" {
  mkrepo o/priv
  visibility o priv private
  visibility o pub public
  git -C "$REPO" remote add pub https://github.com/o/pub.git
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m 'about the secretword'
  for c in "git push pub HEAD && git push origin HEAD" "git push pub HEAD && git stash push -m x"; do
    bash_hook "$c"
    [ "$status" -eq 2 ] || { echo "passed: $c"; false; }
  done
}

@test "push: a URL is read through insteadOf and pushInsteadOf, and one that names GitHub unread is judged" {
  mkrepo o/priv
  visibility o priv private
  visibility o pub public
  git -C "$REPO" config url.https://github.com/.insteadOf gh:
  git -C "$REPO" config url.https://github.com/.pushInsteadOf ghp:
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m 'about the secretword'
  for c in "git push gh:o/pub HEAD" "git push ghp:o/pub HEAD" "git push github:o/pub HEAD"; do
    bash_hook "$c"
    [ "$status" -eq 2 ] || { echo "passed: $c"; false; }
  done
}

@test "push: every push URL of a remote is judged" {
  mkrepo o/priv
  visibility o priv private
  visibility o pub public
  git -C "$REPO" remote add both https://github.com/o/priv.git
  git -C "$REPO" remote set-url --add --push both https://github.com/o/priv.git
  git -C "$REPO" remote set-url --add --push both https://github.com/o/pub.git
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m 'about the secretword'
  bash_hook "git push both HEAD"
  [ "$status" -eq 2 ]
}

# Where the command itself can change where a push goes, or names a remote
# no config holds yet, the hook does not guess.
@test "push: a remote the command changes, expands or adds is judged" {
  mkrepo o/priv
  visibility o priv private
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m 'about the secretword'
  for c in "git push or{ig,}in HEAD" "git push o* HEAD" \
    "git -c remote.origin.pushurl=https://github.com/o/pub.git push" \
    "git -c url.https://github.com/o/pub.git.insteadOf=https://github.com/o/priv.git push" \
    "GIT_CONFIG_COUNT=1 git push" "GIT_DIR=elsewhere/.git git push" \
    "git remote add pub https://github.com/o/pub.git && git push pub HEAD"; do
    rm -f "$ASKED"
    bash_hook "$c"
    [ "$status" -eq 2 ] || { echo "passed: $c"; false; }
  done
}

@test "push: a push behind a command that runs it is judged, and one in no repo does not hide another" {
  mkrepo o/priv
  visibility o priv private
  visibility o pub public
  git -C "$REPO" remote add pub https://github.com/o/pub.git
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m 'about the secretword'
  mkdir -p "$TMP/plain"
  for c in "timeout 60 git push pub HEAD" "xargs git push pub HEAD" "git push pub HEAD; git -C $TMP/plain push"; do
    bash_hook "$c"
    [ "$status" -eq 2 ] || { echo "passed: $c"; false; }
  done
}

@test "push: the branch a push names is what is reviewed, not HEAD" {
  mkrepo o/priv
  visibility o priv private
  visibility o pub public
  git -C "$REPO" remote add pub https://github.com/o/pub.git
  git -C "$REPO" switch -q -c feature
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m 'about the secretword'
  git -C "$REPO" switch -q -
  bash_hook "git push pub feature"
  [ "$status" -eq 2 ]
}

@test "push: one the hook cannot place is judged even in no repo and with no words after it" {
  mkrepo o/priv
  mkdir -p "$TMP/plain"
  hook "$(jq -nc --arg d "$TMP/plain" --arg c 'ls | xargs -I% git -C % push' \
    '{tool_name: "Bash", cwd: $d, tool_input: {command: $c}}')"
  [ -e "$ASKED" ]
}

@test "push: config set for the push, a push URL apart from fetch, or a bare name no remote has is judged" {
  mkrepo o/priv
  visibility o priv private
  visibility o pub public
  git -C "$REPO" remote add pub https://github.com/o/pub.git
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m 'about the secretword'
  bash_hook "git -c branch.$(git -C "$REPO" symbolic-ref --short HEAD).pushRemote=pub push"
  [ "$status" -eq 2 ]
  bash_hook "sudo git push origin HEAD"
  [ "$status" -eq 2 ]
  # Fetched from a private URL, pushed to a public one: what the tracking
  # refs show is fetch's, not the push URL's.
  git -C "$REPO" remote add mine https://github.com/o/priv.git
  git -C "$REPO" remote set-url --push mine https://github.com/o/pub.git
  git -C "$REPO" update-ref refs/remotes/mine/main HEAD
  bash_hook "git push mine HEAD"
  [ "$status" -eq 2 ]
  mkdir "$REPO/stray"
  bash_hook "git push stray HEAD"
  [ "$status" -eq 2 ]
}

@test "push: a tag's commits are reviewed, not HEAD's" {
  mkrepo o/pub
  visibility o pub public
  git -C "$REPO" update-ref refs/remotes/origin/main HEAD
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m 'about the secretword'
  git -C "$REPO" tag v1
  git -C "$REPO" -c user.name=t -c user.email=t@example.com tag -a -m note v2
  git -C "$REPO" reset -q --hard HEAD~1
  for c in "git push origin v1" "git push origin refs/tags/v1" "git push origin v2:refs/tags/v2" \
    "git push --tags origin" "git push origin 'refs/tags/*'"; do
    bash_hook "$c"
    [ "$status" -eq 2 ] || { echo "not judged: $c"; false; }
  done
}

@test "push: an annotated tag's message is reviewed" {
  mkrepo o/pub
  visibility o pub public
  git -C "$REPO" update-ref refs/remotes/origin/main HEAD
  git -C "$REPO" -c user.name=t -c user.email=t@example.com tag -a -m 'about the secretword' v1
  bash_hook "git push origin v1"
  [ "$status" -eq 2 ]
}

@test "push: the message of a tag that goes along with its branch is reviewed" {
  mkrepo o/pub
  visibility o pub public
  git -C "$REPO" update-ref refs/remotes/origin/main HEAD
  git -C "$REPO" -c user.name=t -c user.email=t@example.com tag -a -m 'about the secretword' v1
  for c in "git push --follow-tag origin HEAD" "git push --no-follow-tags --fol" \
    "git -c push.followTags=true push" "git config push.followtags true && git push"; do
    bash_hook "$c"
    [ "$status" -eq 2 ] || { echo "not judged: $c"; false; }
  done
  for v in yes 1; do
    git -C "$REPO" config push.followTags "$v"
    bash_hook "git push origin HEAD"
    [ "$status" -eq 2 ] || { echo "not judged: $v"; false; }
  done
  bash_hook "git push --no-follow-tags"
  [ "$status" -eq 0 ]
  git -C "$REPO" config push.followTags no
  bash_hook "git push origin HEAD"
  [ "$status" -eq 0 ]
}

@test "push: tags read from the command come newest first, by name, behind the commits" {
  mkrepo o/pub
  visibility o pub public
  local u="-c user.name=t -c user.email=t@example.com"
  git -C "$REPO" $u commit -q --allow-empty -m "about the secretword"
  head -c 90000 /dev/zero | tr '\0' a | GIT_COMMITTER_DATE="1700000000 +0000" git -C "$REPO" $u tag -a -F - older
  GIT_COMMITTER_DATE="1800000000 +0000" git -C "$REPO" $u tag -a -m "a note" newer
  bash_hook "git push --tags origin HEAD"
  [ "$status" -eq 2 ]
  [ "$(grep '^tag ' "$ASKED" | tr '\n' ' ')" = "tag newer tag older " ]
}

@test "push: a tag that points at another has both read from the command" {
  mkrepo o/pub
  visibility o pub public
  local u="-c user.name=t -c user.email=t@example.com -c advice.nestedTag=false"
  git -C "$REPO" $u tag -a -m "about the secretword" inner
  git -C "$REPO" $u tag -a -m "a note" outer inner
  bash_hook "git push origin outer"
  [ "$status" -eq 2 ]
}

# Payloads Claude Code never sends, read the way one jq per field reads them:
# an escaped NUL is dropped, every document counts, and what parses before a
# broken one still does.
@test "payload: an escaped NUL, several documents, or a broken tail still reach the reviewer" {
  mkrepo o/pub
  visibility o pub public
  local c="git commit -m 'about the secret\\u0000word'"
  hook "{\"tool_name\":\"Ba\\u0000sh\",\"cwd\":\"$REPO\",\"tool_input\":{\"command\":\"$c\"}}"
  [ "$status" -eq 2 ]
  hook "{\"tool_name\":\"Bash\",\"cwd\":\"$REPO\",\"tool_input\":{\"command\":\"echo hi\"}}
    {\"tool_input\":{\"command\":\"git commit -m 'about the secretword'\"}}"
  [ "$status" -eq 2 ]
  hook "\"text\" {\"tool_name\":\"Bash\",\"cwd\":\"$REPO\",\"tool_input\":{\"command\":\"git commit -m secretword\"}} {"
  [ "$status" -eq 2 ]
  rm -f "$ASKED"
  hook "{\"tool_name\":\"Bash\",\"cwd\":\"$REPO\",\"tool_input\":\"git commit -m secretword\"}"
  [ "$status" -eq 0 ]
  hook "{\"tool_name\":\"Bash\",\"cwd\":\"$REPO\",\"tool_input\":{\"command\":\"git commit -m secretword\"}"
  [ "$status" -eq 0 ]
  hook "{\"tool_name\":[\"Bash\"],\"cwd\":\"$REPO\",\"tool_input\":{\"command\":\"git commit -m secretword\"}}"
  [ "$status" -eq 0 ]
  [ ! -e "$ASKED" ]
}

# A push that sends no commit the remote lacks still has the command, and any
# commit or tag it makes, read: an empty log is not a reason to skip review.
@test "push: nothing new to push still has the command reviewed" {
  mkrepo o/pub
  visibility o pub public
  git -C "$REPO" update-ref "refs/remotes/origin/$(git -C "$REPO" symbolic-ref --short HEAD)" HEAD
  bash_hook "git commit --allow-empty -m 'about the secretword' && git push"
  [ "$status" -eq 2 ]
  bash_hook "git tag -a v1 -m 'about the secretword' && git push origin v1"
  [ "$status" -eq 2 ]
}

@test "commit and push: a repo with no commit yet is still reviewed" {
  REPO="$TMP/repo"
  mkdir -p "$REPO"
  git -C "$REPO" init -q
  git -C "$REPO" remote add origin "https://github.com/o/pub.git"
  visibility o pub public
  bash_hook "git commit --allow-empty -m 'about the secretword' && git push"
  [ "$status" -eq 2 ]
}

# A native jq.exe under Git Bash ends each line it prints with CR LF.
@test "payload: a CR on the tool name or cwd is dropped, as from a native jq.exe" {
  mkrepo o/pub
  visibility o pub public
  local c="git commit -m 'about the secretword'"
  hook "{\"tool_name\":\"Bash\\r\",\"cwd\":\"$REPO\\r\",\"tool_input\":{\"command\":\"$c\"}}"
  [ "$status" -eq 2 ]
}

@test "a judge that prints more than one verdict is taken at its first" {
  mkrepo o/pub
  visibility o pub public
  local yes='echo "{\"private\":true,\"quotes\":[\"x\"],\"why\":\"w\"}"' no='echo "{\"private\":false}"'
  PRIVACY_JUDGE="cat >/dev/null; $yes; $no" bash_hook "git commit -m \"about the weather\""
  [ "$status" -eq 2 ]
  PRIVACY_JUDGE="cat >/dev/null; $no; $yes" bash_hook "git commit -m \"about the weather\""
  [ "$status" -eq 0 ]
}

@test "gh: a read whose words name gh again is still judged as a write" {
  mkrepo o/pub
  visibility o pub public
  bash_hook "gh pr view 1 gh secretword"
  [ "$status" -eq 2 ]
}

@test "commit: an event name that only holds commit-msg is not that event" {
  mkrepo o/pub
  visibility o pub public
  git_hooks_on commit-msg
  for e in xcommit-msg commit-msg-x; do
    git -C "$REPO" config hook.claude-privacy-commit.event "$e"
    hook_on_git 2.54.0 "git commit -m \"the secretword\""
    [ "$status" -eq 2 ] || { echo "left to git: $e"; false; }
  done
  git -C "$REPO" config --add hook.claude-privacy-commit.event commit-msg
  hook_on_git 2.54.0 "git commit -m \"the secretword\""
  [ "$status" -eq 0 ]
}

# outside_hook <command>: the hook on a Bash call run in a directory of no repo.
outside_hook() {
  rm -f "$ASKED"
  hook "$(jq -nc --arg d "$TMP" --arg c "$1" '{tool_name: "Bash", cwd: $d, tool_input: {command: $c}}')"
}

@test "gh: a write from outside every repo is judged by the repo it goes to" {
  mkrepo o/pub
  visibility o pub public
  visibility o priv private
  printf 'secretword\n' >"$REPO/body.md"
  # Named by -R, by the API path or by the checkout it moves to; one that names
  # none counts as public.
  for c in "gh pr create -R o/pub -t secretword" "gh api repos/o/pub/issues -f title=secretword" \
    "cd $REPO && gh pr create -t secretword" "cd repo && gh pr create -t t --body-file body.md" \
    "gh issue create -t secretword"; do
    outside_hook "$c"
    [ "$status" -eq 2 ] || { echo "not judged: $c"; false; }
    grep -q secretword "$ASKED"
  done
  git -C "$REPO" remote set-url origin https://github.com/o/priv.git
  for c in "gh pr create -R o/priv -t secretword" "cd $REPO && gh pr create -t secretword"; do
    outside_hook "$c"
    [ "$status" -eq 0 ] || { echo "judged: $c"; false; }
    [ ! -e "$ASKED" ]
  done
}

@test "a call the check fails to read is blocked, and says why" {
  mkrepo o/pub
  visibility o pub public
  case "$(uname -s)" in MINGW* | MSYS*) skip "sets HOME when it is unset" ;; esac
  # HOME is where the check looks for git's own hook.
  run env -u HOME bash -c 'printf "%s" "$1" | "$2"' _ \
    "$(jq -nc --arg d "$REPO" '{tool_name: "Bash", cwd: $d, tool_input: {command: "git commit -m x"}}')" "$CHECK"
  [ "$status" -eq 2 ]
  [[ "$output" == *"could not be"*"reviewed"* ]]
}

@test "gh: a write is judged whatever git runs in the same command" {
  mkrepo o/pub
  visibility o pub public
  printf 'secretword\n' >"$TMP/body.md"
  git_hooks_on commit-msg pre-push
  for c in "git push && gh pr create -t t --body-file $TMP/body.md" \
    "gh pr comment 3 --body-file $TMP/body.md; git push" \
    "git commit --allow-empty -m x && git push && gh pr create -t t --body-file $TMP/body.md"; do
    rm -f "$ASKED"
    hook_on_git 2.54.0 "$c"
    [ "$status" -eq 2 ] || { echo "not judged: $c"; false; }
    grep -q "=== body.md ===" "$ASKED"
  done
  # Judged by its own repo, not by where the push goes, and beside a push read here.
  git -C "$REPO" remote set-url origin https://github.com/o/priv.git
  visibility o priv private
  hook_on_git 2.54.0 "git push && gh issue create -R o/pub -t secretword"
  [ "$status" -eq 2 ]
  rm -f "$ASKED"
  head -c 70000 /dev/zero | tr '\0' a >"$REPO/large.txt"
  git -C "$REPO" add large.txt
  # --no-verify: a git new enough to run the hook set above would judge this one too.
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --no-verify -m "add a large file"
  bash_hook "git push --no-verify && gh issue create -R o/pub -t t --body-file $TMP/body.md"
  [ "$status" -eq 2 ]
  grep -q "=== body.md ===" "$ASKED"
  # A read beside the push still leaves the push to git, and asks nobody.
  rm -f "$ASKED"
  git -C "$REPO" remote set-url origin https://github.com/o/pub.git
  hook_on_git 2.54.0 "git push && gh pr view 3"
  [ "$status" -eq 0 ]
  [ ! -e "$ASKED" ]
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

@test "the reviewer runs, under a time limit, with timeout, gtimeout or neither" {
  stock_path
  for name in none timeout gtimeout; do
    rm -f "$TMP/limit" "$TMP/stock/timeout" "$TMP/stock/gtimeout"
    if [ "$name" != none ]; then
      printf '#!%s\nshift 2\necho "$*" >"%s"\nshift\nexec "$@"\n' "$BASH" "$TMP/limit" >"$TMP/stock/$name"
      chmod +x "$TMP/stock/$name"
    fi
    on_stock 'privacy_verdict <<<"$1"' "fix: a typo"
    [ "$status" -eq 0 ] || { echo "$name: $output"; false; }
    [[ "$(cat "$TMP/limit")" == "45 claude -p "* ]] || { echo "$name: $(cat "$TMP/limit")"; false; }
    on_stock 'privacy_verdict <<<"$1"' "about the secretword"
    [ "$status" -eq 1 ]
    [[ "$output" == *"found the owner's private life"* ]] || { echo "$name: $output"; false; }
  done
}

@test "the time limit without timeout ends every process, and passes a status on" {
  stock_path
  SECONDS=0
  on_stock 'run_limited 1 bash -c "sleep 20 & sleep 20" | cat; echo "${PIPESTATUS[0]}"'
  [ "$output" = 124 ]
  [ "$SECONDS" -lt 10 ]
  on_stock 'run_limited 5 bash -c "exit 7"'
  [ "$status" -eq 7 ]
}

@test "each part of a command is judged by where it goes itself" {
  mkrepo o/priv
  visibility o priv private
  visibility o pub public
  local u="-c user.name=t -c user.email=t@example.com"
  git -C "$REPO" $u commit -q --allow-empty -m "about the secretword"
  git -C "$REPO" $u tag -a -m "about the secretword" v1
  printf 'secretword\n' >"$REPO/new.txt"
  # What stays in the private repo is left out: its commit, push, tag and body.
  for c in "git add . && git commit -m x && gh issue create -R o/pub -t t" \
    "git push && gh issue create -R o/pub -t t" "git push origin v1; gh issue create -R o/pub -t t" \
    "gh issue create -R o/priv --body-file new.txt && gh issue create -R o/pub -t t"; do
    rm -f "$ASKED"
    bash_hook "$c"
    [ "$status" -eq 0 ] || { echo "judged: $c"; false; }
    grep -q "=== command ===" "$ASKED"
  done
  # A commit goes where a push beside it sends it, whatever its origin.
  git -C "$REPO" remote add pub https://github.com/o/pub.git
  bash_hook "git add . && git commit -m x && git push pub HEAD"
  [ "$status" -eq 2 ]
  git -C "$REPO" $u commit -q --amend --allow-empty -m "a note"
  bash_hook "git add . && git commit -m x && git push pub HEAD"
  [ "$status" -eq 2 ]
}

@test "commit: one in no repo is no change to read, and hides neither a push nor a gh write" {
  mkrepo o/pub
  visibility o pub public
  outside_hook "git commit -m x; gh issue create -R o/pub -t secretword"
  [ "$status" -eq 2 ]
  ! grep -q "change to commit" "$ASKED"
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m "about the secretword"
  for c in "git commit -m x; git -C $REPO push" "git commit -m secretword; sudo git push"; do
    outside_hook "$c"
    [ "$status" -eq 2 ] || { echo "not judged: $c"; false; }
    ! grep -q "change to commit" "$ASKED" || { echo "read a change: $c"; false; }
  done
}

@test "gh: a write whose repo the check cannot know counts as public" {
  mkrepo o/priv
  visibility o priv private
  mkdir "$REPO/gh" "$TMP/plain"
  git init -q "$TMP/gitlab"
  git -C "$TMP/gitlab" remote add origin https://gitlab.com/o/r.git
  git init -q "$TMP/noremote"
  for c in 'cd "$DIR" && gh pr create -t secretword' "gh repo clone o/new && cd new && gh pr create -t secretword" \
    'pushd +1; gh pr create -t secretword' 'cd "$DIR"; pushd /; popd; gh pr create -t secretword' \
    'cd "$DIR"; pushd /; pushd; gh pr create -t secretword' 'cd "$DIR"; cd gh; gh pr create -t secretword' \
    'export GH_REPO="$R"; gh pr create -t secretword' "read -r GH_REPO; export GH_REPO; gh pr create -t secretword" \
    'gh pr create -R "$R" -t secretword' 'gh pr create -R "o/$R" -t secretword' \
    'gh pr create --repo "$(cat repo)" -t secretword' "cd $TMP/gitlab && gh pr create -t secretword" \
    "cd $TMP/noremote && gh pr create -t secretword" "cd $TMP/plain && gh pr create -t secretword"; do
    rm -f "$ASKED"
    bash_hook "$c"
    [ "$status" -eq 2 ] || { echo "not judged: $c"; false; }
  done
  # Known to be private, from the session's own checkout and from elsewhere.
  for c in "gh pr create -t secretword" "gh pr create -R o/priv -t secretword" "gh pr create -Ro/priv -t secretword" \
    "cd gh && gh pr create -t secretword" '(cd "$DIR" && ls); gh pr create -t secretword' \
    "cd \"\$DIR\"; cd $REPO && gh pr create -t secretword" 'cd "$DIR"; gh pr create -R o/priv -t secretword' \
    "export GH_REPO=o/priv; gh pr create -t secretword" "gh pr create -t 'the GH_REPO secretword' -b gh"; do
    rm -f "$ASKED"
    bash_hook "$c"
    [ "$status" -eq 0 ] || { echo "judged: $c"; false; }
    [ ! -e "$ASKED" ]
  done
}

@test "gh: a repo named by a glued -R or an exported GH_REPO is judged" {
  mkrepo o/priv
  visibility o priv private
  visibility o pub public
  for c in "gh pr create -Ro/pub -t secretword" "gh pr create -R=o/pub -t secretword" \
    "export GH_REPO=o/pub; gh pr create -t secretword" "gh pr create -R o/priv -R o/pub -t secretword"; do
    rm -f "$ASKED"
    bash_hook "$c"
    [ "$status" -eq 2 ] || { echo "not judged: $c"; false; }
  done
  TOOL=PowerShell bash_hook "\$env:GH_REPO = 'o/pub'; gh pr create -t secretword"
  [ "$status" -eq 2 ]
}

@test "gh: the session's own checkout counts, also when gh moves to another" {
  mkrepo o/pub
  visibility o pub public
  visibility o priv private
  git init -q "$TMP/priv"
  git -C "$TMP/priv" remote add origin https://github.com/o/priv.git
  bash_hook "cd $TMP/priv && gh pr create -t secretword"
  [ "$status" -eq 2 ]
}

@test "gh: one run by another command is judged where it runs" {
  mkrepo o/priv
  visibility o priv private
  visibility o pub public
  git init -q "$TMP/pub"
  git -C "$TMP/pub" remote add origin https://github.com/o/pub.git
  for c in "timeout 60 gh pr create -t secretword" "sudo -u me env A=1 gh pr create -t secretword" \
    "echo 1 | xargs -I {} gh pr close {} -c secretword"; do
    bash_hook "gh pr list; cd $TMP/pub && $c"
    [ "$status" -eq 2 ] || { echo "not judged: $c"; false; }
  done
}

@test "gh: the word gh among another command's arguments runs nothing there" {
  mkrepo o/priv
  visibility o priv private
  for c in "which gh" "brew install gh" "timeout 60 brew install gh"; do
    bash_hook "cd $TMP; $c; cd $REPO && gh pr create -t secretword"
    [ "$status" -eq 0 ] || { echo "judged: $c"; false; }
    [ ! -e "$ASKED" ]
  done
}

@test "a file under the home directory, or a process substitution, is read where it is" {
  mkrepo o/pub
  visibility o pub public
  printf 'a note\n' >"$HOME/body.md"
  for c in 'gh pr create -t t -F ~/body.md' 'gh pr create -t t --body-file "$HOME/body.md"' \
    'git commit --allow-empty -F ~/body.md' 'gh pr create -t t --body-file <(echo "a note")'; do
    rm -f "$ASKED"
    bash_hook "$c"
    [ "$status" -eq 0 ] || { echo "refused: $c: $output"; false; }
    grep -q "a note" "$ASKED"
  done
  bash_hook 'gh pr create -t t --body-file <(echo secretword)'
  [ "$status" -eq 2 ]
  [[ "$output" == *'"secretword"'* ]]
}

@test "commit: one beside a push of unknown place is reviewed" {
  mkrepo o/priv
  visibility o priv private
  printf 'secretword\n' >"$REPO/new.txt"
  git init -q "$TMP/other"
  for c in "cd $TMP; sudo git push" "cd $TMP/other; sudo git push"; do
    bash_hook "git add . && git commit -m x; $c"
    [ "$status" -eq 2 ] || { echo "not judged: $c"; false; }
  done
}

@test "a file named for the text that cannot be read blocks a write to a public repo" {
  mkrepo o/pub
  visibility o pub public
  visibility o priv private
  for c in 'cd "$DIR" && gh pr create -R o/pub -t t --body-file body.md' "gh issue create -t t -F ~/body.md" \
    'gh release create v1 -F "$NOTES"' "git commit --allow-empty -F msg.txt"; do
    bash_hook "$c"
    [ "$status" -eq 2 ] || { echo "passed: $c"; false; }
    [[ "$output" == *"could not be read"*"could not be"*"reviewed"* ]] || { echo "$output"; false; }
  done
  # Nothing to read: stdin, a file the command writes from its own text, a field
  # of gh api, and a write to a private repo.
  for c in "echo x | gh pr create -t t --body-file -" "echo x > body.md; gh pr create -t t -F body.md" \
    "gh api repos/o/pub/issues -F title=t" "gh pr create -R o/priv -t t -F body.md"; do
    bash_hook "$c"
    [ "$status" -eq 0 ] || { echo "blocked: $c"; false; }
  done
}

@test "commit: a message file is reviewed" {
  mkrepo o/pub
  visibility o pub public
  printf 'secretword\n' >"$TMP/msg.txt"
  for c in "git commit --no-verify --allow-empty -F $TMP/msg.txt" "git -C $TMP/repo commit --file=../msg.txt"; do
    bash_hook "$c"
    [ "$status" -eq 2 ] || { echo "not judged: $c"; false; }
    [[ "$output" == *'"secretword"'* ]]
  done
}

@test "commit: one made in a worktree goes where its repo is pushed" {
  mkrepo o/priv
  visibility o priv private
  visibility o pub public
  git -C "$REPO" remote add pub https://github.com/o/pub.git
  git -C "$REPO" worktree add -q "$TMP/tree"
  printf 'secretword\n' >"$TMP/tree/new.txt"
  bash_hook "cd $TMP/tree && git add . && git commit -m x; cd $REPO && git push pub tree"
  [ "$status" -eq 2 ]
}

@test "push: the name of a lightweight tag is reviewed" {
  mkrepo o/pub
  visibility o pub public
  git -C "$REPO" update-ref refs/remotes/origin/main HEAD
  git -C "$REPO" tag secretword
  for c in "git push --tags" "git push origin 'refs/tags/*'"; do
    bash_hook "$c"
    [ "$status" -eq 2 ] || { echo "not judged: $c"; false; }
  done
}

@test "gh: a directory named gh is a directory" {
  mkrepo o/priv
  visibility o priv private
  git init -q "$TMP/gh"
  git -C "$TMP/gh" remote add origin https://github.com/o/priv.git
  outside_hook "cd gh && gh pr create -t secretword"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ ! -e "$ASKED" ]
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

@test "gh: a write is found wherever its gh and its options stand" {
  two_repos
  for c in "gh -R o/pub pr create -t secretword" "gh pr -R o/pub create -t secretword" \
    "/usr/bin/gh pr create -t secretword" "timeout 60 gh pr create -t secretword" \
    "env A=1 gh issue create -t secretword" "command gh pr comment 3 -b secretword" \
    "echo 3 | xargs gh pr comment -b secretword" "flock lock gh pr create -t secretword" \
    "if true; then /opt/bin/gh pr create -t secretword; fi"; do
    judged "$c"
  done
}

@test "gh: every subcommand that is not known to only read is a write" {
  two_repos
  for c in "gh repo edit --description secretword" "gh label create secretword" \
    "gh workflow run ci.yml -f note=secretword" "gh newthing secretword"; do
    judged "$c"
  done
  REPO="$TMP/priv"
  for c in "gh gist create - <<<secretword" "gh repo create o/new --public -d secretword" \
    "gh repo edit o/pub -d secretword"; do
    judged "$c"
  done
  for c in "gh repo create o/new --private -d secretword" "gh repo edit o/priv -d secretword" \
    "gh repo edit -d secretword" "gh label create secretword" "gh workflow run ci.yml -f note=secretword"; do
    passed "$c"
  done
}

@test "gh: a repo made public and pushed in one call has its commits reviewed" {
  two_repos
  REPO="$TMP/priv"
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m "about the secretword"
  judged "gh repo create o/new --public --source=. --push"
}

@test "gh: a gist's files are reviewed, and one that cannot be read blocks it" {
  two_repos
  REPO="$TMP/priv"
  printf 'secretword\n' >"$REPO/a.md"
  judged "gh gist create -d note a.md"
  judged "gh gist edit 0123abcd --add a.md"
  refused "gh gist create missing.md"
}

@test "gh: a read, or a call that publishes no text, never asks the reviewer" {
  two_repos
  for r in "$REPO" "$TMP/priv"; do
    REPO=$r
    for c in "gh pr view 3 --json title -q .title" "gh pr view \"\$N\" --comments | head" "gh -R o/pub pr list" \
      "gh run view 12 --log-failed" "gh run rerun 12" "gh repo view o/pub" "gh search issues secretword" \
      "gh auth status" "gh --version" "gh pr create --help" "gh secret list" "which gh" "grep -n gh a.md" \
      "timeout 20 gh pr checks 3 --watch" "gh workflow list" "gh release download v1 -p '*.zip'" \
      "gh api repos/o/pub/pulls --paginate --jq '.[].title'" "gh api \"repos/\$R/pulls/3/comments\"" \
      "gh api -H 'Accept: x' /repos/o/pub/readme" "gh api \"\$URL\" --jq .x" "gh api graphql -f query=\"\$Q\"" \
      "gh api graphql -F query=@q.graphql -F n=3" "gh api user -q .login" \
      "gh api graphql -F n=3 -f query='query(\$n:Int!) { repository(owner:\"o\", name:\"pub\") { id } }'"; do
      passed "$c"
    done
  done
}

@test "a file given to a write by any option is reviewed" {
  two_repos
  printf 'secretword\n' >"$REPO/b.md"
  git -C "$REPO" add b.md
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q -m x
  for c in "gh release create v1 --notes-file b.md" "gh api repos/o/pub/issues --input b.md" \
    "gh api repos/o/pub/issues -F title=t -F body=@b.md" "gh api repos/o/pub/issues --field 'body=@b.md'" \
    "gh pr create -t t -Fb.md" "gh pr create -t t -dF b.md" "gh pr create -t t --body-file=b.md" \
    "gh pr create -t t -F - < b.md" "gh pr create -t t --body-file /dev/stdin <b.md" \
    "cat b.md | gh pr comment 3 -F -" "head -5 b.md | sed s/x/y/ | gh api repos/o/pub/issues --input -" \
    "jq -n --rawfile b b.md '{body:\$b}' | gh api repos/o/pub/issues --input -" \
    "git commit --allow-empty -aF b.md" "git commit --allow-empty -Fb.md" "git commit --allow-empty -F - < b.md" \
    "git commit --allow-empty --fil=b.md" "cat b.md | git commit --allow-empty -F -"; do
    judged "$c"
  done
}

@test "text that reaches a public write from where it cannot be read blocks it" {
  two_repos
  for c in "gh release create v1 --notes-file missing.md" "gh api repos/o/pub/issues --input missing.json" \
    "gh api repos/o/pub/issues -F body=@missing.md" "gh pr create -t t -dF missing.md" \
    "gh pr create -t t -F - < missing.md" "cat \"\$F\" | gh pr comment 3 -F -" \
    "./notes.sh | gh pr comment 3 -F -" "(cat a.md; ./notes.sh) | gh pr comment 3 -F -" \
    "gh pr comment 3 -F -" "git commit --allow-empty -Fmissing" "./notes.sh | git commit --allow-empty -F -"; do
    refused "$c"
  done
}

@test "a write whose text is in the command, or goes to a private repo, needs no file" {
  two_repos
  for c in "gh pr create -t t --body-file - <<'E'
a note
E" "cat <<'E' | gh pr comment 3 -F -
a note
E" "printf 'a note' | gh pr comment 3 -F -" "gh api repos/o/pub/issues -f body=@name" \
    "gh pr comment 3 -b '-F missing.md'" "git commit --allow-empty -m '-F missing' -m x" \
    "git commit --allow-empty -amF" "jq -n '{body:\"a note\"}' | gh api repos/o/pub/issues --input -"; do
    bash_hook "$c"
    [ "$status" -eq 0 ] || { echo "blocked: $c: $output"; false; }
  done
  for c in "gh pr create -R o/priv -t t -dF missing.md" "gh api repos/o/priv/issues --input missing.json" \
    "./notes.sh | gh pr comment 3 -R o/priv -F -" "gh api repos/o/priv/issues -F body=@missing.md"; do
    passed "$c"
  done
}

@test "gh: a write to a place the check cannot name counts as public" {
  two_repos
  REPO="$TMP/priv"
  for c in "gh api \"repos/\$R/issues\" -f title=secretword" "gh api \"\$URL\" -f title=secretword" \
    "gh api repositories/123/issues -f title=secretword" "gh api gists -f description=secretword" \
    "gh issue close \"https://github.com/\$R/issues/3\" -c secretword" \
    "gh issue transfer 3 o/pub # secretword"; do
    judged "$c"
  done
  for c in "gh pr comment \"\$N\" -R o/priv -b secretword" "gh pr comment 3 -b \"\$BODY secretword\"" \
    "gh pr edit 3 --add-label \"\$L\" -t secretword" "gh api repos/o/priv/issues -f title=\"\$T secretword\"" \
    "gh api 'repos/{owner}/{repo}/issues' -f title=secretword" "timeout 60 gh pr create -t secretword" \
    "gh release create \"\$TAG\" -n secretword" "gh api -X PATCH repos/o/priv/pulls/3 -f body=secretword" \
    "gh -R o/priv pr create -t secretword" "gh pr merge \"\$N\" --squash -b secretword" \
    "for n in 3 4; do gh issue close \"\$n\" -c secretword; done" "gh pr comment \"\$N\" -b secretword" \
    "echo 3 | xargs gh pr comment -b secretword" "git worktree add ../wt && cd ../wt && gh pr create -t secretword" \
    'cd "$(git rev-parse --show-toplevel)" && gh pr create -t secretword'; do
    passed "$c"
  done
}

@test "gh: a repo named in a bundle of short options is the one judged" {
  two_repos
  passed "gh pr create -dR o/priv -t secretword"
  REPO="$TMP/priv"
  judged "gh pr create -dR o/pub -t secretword"
  judged "gh pr create -dRo/pub -t secretword"
}

@test "gh: a write goes to the remote gh picks, not always origin" {
  two_repos
  REPO="$TMP/priv"
  git -C "$REPO" remote add mirror https://github.com/o/pub.git
  passed "gh pr create -t secretword"
  # What gh was told to use, by a remote's name or by a repo.
  git -C "$REPO" config remote.mirror.gh-resolved base
  judged "gh pr create -t secretword"
  git -C "$REPO" config --unset remote.mirror.gh-resolved
  git -C "$REPO" config remote.origin.gh-resolved o/pub
  judged "gh pr create -t secretword"
  git -C "$REPO" config --unset remote.origin.gh-resolved
  git -C "$REPO" remote rename mirror upstream
  judged "gh pr create -t secretword"
  git -C "$REPO" config remote.origin.gh-resolved base
  passed "gh pr create -t secretword"
}

@test "commit and push: one in a directory the check cannot read is judged by the last it could" {
  two_repos
  REPO="$TMP/priv"
  git -C "$TMP/priv" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m "about the secretword"
  for c in 'cd "$(git rev-parse --show-toplevel)" && git commit -m secretword && git push' \
    "git worktree add ../wt && cd ../wt && git commit -m secretword && git push -u origin HEAD" \
    'cd "$DIR" && git push' 'git -C "$R" push origin HEAD' 'git -C "$R" commit -m secretword' \
    "git init /tmp/zz; git push" "git init new && git -C new commit -m secretword" \
    "mkdir new && cd new && git init && git commit -m secretword"; do
    passed "$c"
  done
  REPO="$TMP/repo"
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m "about the secretword"
  judged 'cd "$DIR" && git push'
  judged 'git -C "$R" push'
  # From no repo at all, none is known to be private.
  mkdir "$TMP/empty"
  REPO="$TMP/empty"
  for c in 'cd "$DIR" && git commit -m secretword' 'git -C "$DIR" push origin secretword' \
    "git init && git remote add origin https://github.com/o/pub.git && git push origin secretword"; do
    judged "$c"
  done
}

@test "commit: each one in a command is judged, whatever comes after it" {
  two_repos
  printf 'secretword\n' >"$REPO/new.txt"
  for c in 'git add . && git commit -m x; cd "$DIR" && git commit -m y' \
    "git add . && git commit -m x; git init /tmp/zz; git -C /tmp/zz commit -m y" \
    "git add . && git commit -m x; git -C $TMP/priv commit -m y"; do
    judged "$c"
  done
}

@test "commit: one that a repo made public in the same command pushes is reviewed" {
  two_repos
  git init -q "$TMP/new"
  REPO="$TMP/new"
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m x
  printf 'secretword\n' >"$REPO/new.txt"
  judged "git add . && git commit -m x && gh repo create o/new --public --source=. --push"
}

@test "gh: a call that makes a repo public is reviewed, and what was known of the repo is dropped" {
  two_repos
  REPO="$TMP/priv"
  for c in "gh repo edit --visibility public -d secretword" "gh repo edit o/priv --visibility=public -d secretword" \
    "gh api -X PATCH repos/o/priv -F private=false -f description=secretword"; do
    visibility o priv private
    judged "$c"
    [ ! -e "$XDG_STATE_HOME/public-privacy-check/o%priv" ]
  done
  visibility o priv private
  passed "gh repo edit --visibility private -d secretword"
}

@test "PowerShell: a string piped to a write is in the command" {
  two_repos
  printf 'secretword\n' >"$REPO/b.md"
  export TOOL=PowerShell
  for c in "'a secretword' | gh pr comment 3 -F -" "@'
a secretword
'@ | gh pr comment 3 -F -" "Get-Content b.md | gh pr comment 3 -F -"; do
    judged "$c"
  done
}

@test "a call that takes too long to read is refused in time" {
  two_repos
  local c="" i
  printf 'a note\n' >"$REPO/b.md"
  for ((i = 0; i < 60; i++)); do c+="cat b.md | gh pr comment $i -F -; "; done
  SECONDS=0
  bash_hook "$c"
  [ "$status" -eq 0 ]
  [ "$SECONDS" -lt 12 ]
  # Past its time before the first file, and before the reviewer. SECONDS counts on
  # from the environment's.
  for c in "$c" "git commit --allow-empty -m x"; do
    export SECONDS=55
    refused "$c"
  done
}

@test "the visibility lookups of one call share a time limit, and the rest count as public" {
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/claude_privacy_lib.sh"
  # The most a call can wait here, before the hook's own 60 s.
  [ "$((PRIVACY_LOOKUP_SECONDS + 1 + PRIVACY_JUDGE_SECONDS + PRIVACY_KILL_SECONDS))" -le 57 ]
  mkdir -p "$TMP/bin"
  printf '#!/bin/sh\necho x >>"%s"\nsleep 1\nexit 28\n' "$TMP/lookups" >"$TMP/bin/curl"
  chmod +x "$TMP/bin/curl"
  PATH="$TMP/bin:$PATH" PRIVACY_LOOKUP_SECONDS=1
  visibility o known private
  for r in a b c d e; do is_public o "$r" || false; done
  [ "$(wc -l <"$TMP/lookups")" -le 2 ]
  # One not asked is not remembered as unanswered; one kept from before still answers.
  [ ! -e "$XDG_STATE_HOME/public-privacy-check/o%e.failed" ]
  if is_public o known; then false; fi
}

@test "the time limit ends a command that ignores the first signal, with timeout or without" {
  stock_path
  for name in none timeout; do
    [ "$name" = none ] || ln -s "$(command -v timeout || command -v gtimeout || echo /missing)" "$TMP/stock/timeout"
    [ "$name" = none ] || [ -x "$TMP/stock/timeout" ] || continue
    # The command itself, then one it leaves behind, holds the pipe.
    for c in 'trap "" TERM; sleep 20; :' '(trap "" TERM; exec sleep 20) & exec sleep 20'; do
      # perl ends both the same way.
      [[ "$name $c" != "none trap"* ]] || continue
      SECONDS=0
      on_stock 'PRIVACY_KILL_SECONDS=1; run_limited 1 bash -c "$1" | cat; echo "${PIPESTATUS[0]}"' "$c"
      [ "$SECONDS" -lt 8 ] || { echo "$name waited for: $c"; false; }
      [[ "$output" == 124 || "$output" == 137 ]] || { echo "$name: $output"; false; }
    done
  done
}

@test "an empty option value keeps the option after it" {
  two_repos
  printf 'secretword\n' >"$REPO/b.md"
  judged "gh release create v1 --title \"\" --notes-file b.md"
  judged "gh pr create -t '' -F b.md"
  REPO="$TMP/priv"
  judged "gh issue create -t secretword --body \"\" -R o/pub"
  passed "gh issue create -t secretword --body \"\""
}

@test "gh: a graphql or project write is judged by its checkout or a URL in it, where it holds text" {
  two_repos
  local q='mutation { addComment(input:{subjectId:"X", body:"secretword"}) { clientMutationId } }' c r
  local here="gh api graphql -f query=\"\$(cat <<'EOF'
$q
EOF
)\""
  printf '%s\n' "$q" >"$REPO/add.graphql"
  cp "$REPO/add.graphql" "$TMP/priv/"
  local writes=("gh api graphql -f query='$q'" "$here" "gh api graphql -F query=@add.graphql" "Q='$q'
gh api graphql -f query=\"\$Q\"" "gh api graphql -f query=\"\$(cat add.graphql)\"" \
    "gh api graphql -F query=@- < add.graphql" "gh api graphql --input add.graphql" \
    "gh api graphql -F query=@- <<'EOF'
$q
EOF" "gh api graphql -f query=\"\$Q\" -f body=secretword" \
    "gh api graphql -f query='mutation(\$b:String!) { x(input:{body:\$b}) { id } }' -f b=secretword" \
    "gh project create --owner o --title secretword" "gh project item-create 1 --owner o --title t --body secretword" \
    "gh project item-edit --id X --text secretword")
  for c in "${writes[@]}"; do judged "$c"; done
  REPO="$TMP/priv"
  for c in "${writes[@]}"; do passed "$c"; done
  judged "gh api graphql -f query='mutation { x(body:\"secretword https://github.com/o/pub/issues/3\") { id } }'"
  for r in "$TMP/repo" "$TMP/priv"; do
    REPO=$r
    for c in "gh project item-add 1 --owner o --url https://github.com/o/priv/issues/3" \
      "gh project item-edit --id X --field-id F --project-id P --single-select-option-id O" \
      "gh api graphql -f query='mutation { resolveReviewThread(input:{threadId:\"X\"}) { thread { id } } }'" \
      "gh api graphql -F query=@missing.graphql -f owner=o -f name=pub" \
      "gh api graphql -f query=\"\$Q\" -f owner=o -f name=pub"; do
      passed "$c"
    done
  done
}

@test "gh: a graphql query the command writes or pipes is read" {
  two_repos
  local q='mutation { addComment(input:{subjectId:"X", body:"secretword"}) { clientMutationId } }' c
  printf '%s\n' "$q" >"$REPO/add.graphql"
  printf 'query { viewer { login } }\n' >"$REPO/read.graphql"
  for c in "cat > q.graphql <<'E'
$q
E
gh api graphql -F query=@q.graphql" "cat add.graphql | gh api graphql -F query=@-" \
    "echo '$q' | gh api graphql -F query=@-"; do
    judged "$c"
  done
  passed "cat read.graphql | gh api graphql -F query=@-"
}

@test "gh: a move that stays in the checkout is known in every spelling of it" {
  two_repos
  # shellcheck disable=SC2016 # as typed
  local top='$(git rev-parse --show-toplevel)' pub=$REPO c
  printf 'secretword\n' >"$REPO/body.md"
  REPO="$TMP/priv"
  for c in "git fetch && cd \"$top\" && gh pr create -t x -F body.md" \
    "cd \"$top/sub\" && gh pr create -t secretword" \
    "export ROOT=$top; cd \"\$ROOT\" && gh pr create -t secretword" \
    "git worktree add ./wt && cd wt && gh pr create -t secretword"; do
    passed "$c"
  done
  judged "cd $pub && cd \"$top\" && gh pr create -t secretword"
  # Where the place stays unknown, the session's directory is where a file is looked for.
  REPO=$pub
  judged 'cd "$DIR" && gh pr create -t x -F body.md'
  refused 'cd "$DIR" && gh pr create -t x -F missing.md'
}

@test "gh: the commits of a repo made public from \$PWD or a full path are reviewed" {
  two_repos
  REPO="$TMP/priv"
  git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m "about the secretword"
  judged 'gh repo create o/x --public --source="$PWD" --push'
  judged "cd \"\$DIR\" && gh repo create o/x --public --source=$REPO --push"
  refused 'cd "$DIR" && gh repo create o/x --public --source=. --push'
}

@test "gh: a worktree is of the repo it was added to, and any other unknown place counts as public" {
  two_repos
  local pub=$REPO c
  REPO="$TMP/priv"
  for c in "git -C $pub worktree add $TMP/wt && cd $TMP/wt && gh pr create -t secretword" \
    "cd $pub && git worktree add ../wt && cd ../wt && gh pr create -t secretword" \
    "git worktree add ../wt && cd \"\$DIR\" && gh pr create -t secretword" \
    "cd \"\$(git -C \"\$R\" rev-parse --show-toplevel)\" && gh pr create -t secretword" \
    "git rev-parse --show-toplevel && cd $TMP/none && gh pr create -t secretword"; do
    judged "$c"
  done
  for c in "git worktree add -b x ../wt origin/main && cd ../wt/sub && gh pr create -t secretword" \
    "git -C $TMP/priv worktree add $TMP/wt && cd $TMP/wt && gh pr create -t secretword" \
    "git worktree add \"\$WT\" -b x && cd \"\$WT\" && gh pr create -t secretword" \
    "ROOT=\$(git rev-parse --show-toplevel) && cd \"\$ROOT\" && gh pr create -t secretword" \
    "cd \"\$(git rev-parse --show-toplevel 2>/dev/null)\" && gh pr create -t secretword"; do
    passed "$c"
  done
}

@test "text a jq or a group pipes to a public write is reviewed, each part of it" {
  two_repos
  printf 'secretword\n' >"$REPO/b.md"
  local jq="gh api repos/o/pub/issues --input -" c
  for c in "jq -n --arg b \"\$BODY\" '{body:\$b, title:\"secretword\"}' | $jq" \
    "jq -n --arg b \"\$(cat <<'E'
secretword
E
)\" '{body:\$b}' | $jq" "jq -n --arg t \"\$T\" --rawfile b b.md '{title:\$t, body:\$b}' | $jq" \
    "jq -Rs '{body:.}' b.md | $jq" "{ echo a; cat b.md; } | gh pr comment 3 -F -" \
    "(echo a && cat b.md) | sed 's/a/b/' | gh pr comment 3 -F -" "(cat b.md; echo a) | gh pr comment 3 -F -" \
    "{ echo a
echo \"\$(date) \$(cat b.md)\"
} | gh pr comment 3 -F -" \
    "cat b.md | { gh pr comment 3 -F -; }" "{ cat b.md | gh pr comment 3 -F -; }" \
    "cat *.md | gh pr comment 3 -F -"; do
    judged "$c"
  done
  for c in "{ echo a; ./notes.sh; } | gh pr comment 3 -F -" "{ ./notes.sh; echo a; } | gh pr comment 3 -F -" \
    "jq -n --rawfile b \"\$F\" '{body:\$b}' | $jq" "jq . \"\$F\" | $jq" "jq . missing.json | $jq"; do
    refused "$c"
  done
}

@test "gh: a gist's files named by a pattern are reviewed" {
  two_repos
  REPO="$TMP/priv"
  printf 'a note\n' >"$REPO/a note.md"
  refused "gh gist create *.txt"
  printf 'secretword\n' >"$REPO/b.md"
  judged "gh gist create *.md"
}

@test "gh: a repo made and published in one command is refused, with what to do instead" {
  two_repos
  mkdir "$TMP/empty"
  for r in "$TMP/empty" "$TMP/priv"; do
    REPO=$r
    refused "mkdir x && cd x && git init && git commit -m a && gh repo create o/x --public --source=. --push"
    [[ "$output" == *"in an earlier"*"command, then create the repo"* ]]
  done
}

@test "gh: every subcommand that only reads never asks the reviewer" {
  two_repos
  for c in "gh ruleset list" "gh ruleset check main" "gh org list" "gh codespace list" \
    "gh attestation verify a -R o/pub" \
    "gh completion -s zsh" "gh licenses" "gh gpg-key list" "gh co 3" "gh agent-task list" "gh release verify v1" \
    "gh repo autolink list" "gh repo license view mit" "gh repo gitignore list" "gh newthing list"; do
    passed "$c"
  done
}

@test "the reviewer is not started with no time left" {
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/claude_privacy_lib.sh"
  privacy_in_time() { :; }
  run_limited() { echo "$1" >"$TMP/limit"; }
  claude() { :; }
  unset PRIVACY_JUDGE
  PRIVACY_DEADLINE=$SECONDS
  if judge <<<x; then false; fi
  [ ! -e "$TMP/limit" ]
}
