#!/usr/bin/env bats

# Tests for bin/claude_public_privacy_check.sh: what a commit or push sends to a public repo
# reaches the reviewer, its verdict blocks or passes the call, and a private repo or
# an unrelated command never asks it. The gh calls are in claude_public_privacy_gh.bats.

# shellcheck source=/dev/null
. "$BATS_TEST_DIRNAME/privacy_check_fixture.sh"

@test "commit: an untracked file the command adds is reviewed and blocks" {
  mkrepo o/pub
  visibility o pub public
  printf 'secretword\n' >"$REPO/a.txt"
  bash_hook "git add a.txt && git commit -m x"
  [ "$status" -eq 2 ]
  [[ "$output" == *'"secretword"'* ]]
  [[ "$output" == *"names a relative"* ]]
}

@test "commit: a file already staged for the first commit is reviewed" {
  mkrepo o/pub
  git -C "$REPO" update-ref -d HEAD
  visibility o pub public
  printf 'secretword\n' >"$REPO/a.txt"
  git -C "$REPO" add a.txt
  bash_hook "git commit -m x"
  [ "$status" -eq 2 ]
  [[ "$output" == *'"secretword"'* ]]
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

# PowerShell has no backslash escape: the quote after it closes the string.
@test "PowerShell: a backslash before a quote does not hide what follows" {
  mkrepo o/pub
  visibility o pub public
  TOOL=PowerShell bash_hook "echo \"C:\\temp\\\"; gh issue create -t secretword"
  [ -e "$ASKED" ]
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
  # Passing at all means it beat the hook's own deadline. The tighter bound catches it
  # getting slower with length, where a process starts fast enough to tell: not in Git Bash.
  [ "$status" -eq 0 ]
  case "$(uname -s)" in MINGW* | MSYS*) ;; *) [ "$SECONDS" -lt 12 ] ;; esac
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
