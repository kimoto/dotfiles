#!/usr/bin/env bats

# Tests for bin/claude_public_privacy_check.sh: what gh or the GitHub MCP writes to a public repo
# reaches the reviewer, its verdict blocks or passes the call, and a private repo or
# an unrelated command never asks it. Apart from the commits and pushes, so CI can share them out.

# shellcheck source=/dev/null
. "$BATS_TEST_DIRNAME/privacy_check_fixture.sh"

@test "gh pr create --body-file: the file is reviewed" {
  mkrepo o/pub
  visibility o pub public
  printf 'Summary\n\nsecretword\n' >"$TMP/body.md"
  bash_hook "gh pr create --title t --body-file $TMP/body.md"
  [ "$status" -eq 2 ]
  grep -q "=== body.md ===" "$ASKED"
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

# A word quoted inside another word is text: gh in a search is not a call.
@test "gh: a gh inside a quoted argument is not another call" {
  mkrepo o/pub
  visibility o pub public
  bash_hook 'gh pr list --search "foo gh bar"'
  [ "$status" -eq 0 ]
  [ ! -e "$ASKED" ]
}

@test "gh: a read whose words name gh again is still judged as a write" {
  mkrepo o/pub
  visibility o pub public
  bash_hook "gh pr view 1 gh secretword"
  [ "$status" -eq 2 ]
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

@test "gh: a directory named gh is a directory" {
  mkrepo o/priv
  visibility o priv private
  git init -q "$TMP/gh"
  git -C "$TMP/gh" remote add origin https://github.com/o/priv.git
  outside_hook "cd gh && gh pr create -t secretword"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ ! -e "$ASKED" ]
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
