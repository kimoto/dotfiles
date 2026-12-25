#!/usr/bin/env bats

# Tests for bin/claude_shell_cmd.sh: shell_cmd_read_to reads a command as the
# shell reads it, one line, with the words git and gh will get. In the output
# here a blank that quoting kept in a word shows as _, and any other
# character quoting made text, as ~.

bats_require_minimum_version 1.5.0

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/git_fixture_helpers.sh"
  # Nothing here runs git, but the commands read do name it.
  isolate_git_env
  # shellcheck source=/dev/null
  . "$REPO_ROOT/bin/claude_shell_cmd.sh"
}

# read_as <expected> <command> [tool]
read_as() {
  local got
  shell_cmd_read_to "${3:-Bash}" "$2"
  got=$(printf '%s' "$REPLY" | tr '\037\036' '_~')
  [ "$got" = "$1" ] || { printf 'command:  %s\nexpected: %s\ngot:      %s\n' "$2" "$1" "$got"; return 1; }
}

@test "quotes and escapes are resolved, and a quoted blank keeps a word whole" {
  read_as "git push -u origin x" "git 'pu'sh -u origin \"x\""
  read_as "gh api x --field=t=a_b" "gh api x '--field=t=a b'"
  read_as "echo git_push" 'echo git\ push'
  read_as "echo a~b" "echo 'a;b'"
}

@test "an empty quoted word is a word" {
  read_as "gh x -b ~ -R o/r" 'gh x -b "" -R o/r'
  read_as "gh x -t ~ ~ -d" "gh x -t '' '' -d"
}

@test "a backslash before a line break leaves nothing behind" {
  read_as "gh api x -f a=b" $'gh api x -\\\nf a=b'
  read_as "git push" $'git \\\npush'
  read_as "echo a~" $'echo "a\\\n;"'
}

@test "a substitution keeps a \$ in its word, and its commands run first" {
  read_as "( echo POST ) ; gh api x -X \$~" 'gh api x -X "$(echo POST)"'
  read_as "( git push ) ; echo \$~" 'echo `git push`'
  read_as "( ( git push ) ; echo \$~ ) ; echo \$~" 'echo $(echo $(git push))'
  read_as "( git push ) ; diff ~ y" 'diff <(git push) y'
  read_as "echo \$~ ; git push" 'echo $(( (1<<n) + 1 )); git push'
  read_as "~ ; git push" '(( x << 2 )); git push'
}

@test "a backtick substitution ends at its closing backtick, so a cd in it stays in it" {
  # Read on, and the push would be judged as one made in /x.
  read_as '( cd /x ) ; echo $~ && git push' 'echo `cd /x` && git push'
}

@test "a \$ that quoting made text is not an expansion" {
  read_as "gh api x --jq ~ENV.X" "gh api x --jq '\$ENV.X'"
  read_as "echo ~HOME \$HOME" "echo \\\$HOME \"\$HOME\""
}

@test "a comment is gone, and a # inside a word or a quote is not one" {
  read_as "echo a" "echo a # git push"
  read_as "echo a#b \${#x}" 'echo a#b ${#x}'
  read_as "echo a_b_#_c" $'echo "a\nb # c"'
}

@test "a here-document body is gone, and what follows it is read" {
  read_as "cat << A << B ; git push -u" $'cat <<A <<"B"\ngit push\nA\ngh pr\nB\ngit push -u'
  read_as "cat <<- EOF ; echo after" $'cat <<-EOF\n\tgit push\n\tEOF\necho after'
  read_as "echo a_b_#_c << EOF ; echo after" $'echo "a\nb # c" <<EOF\ngit push\nEOF\necho after'
  read_as "gh issue comment 1 --body see_~~EOF ; git push ; EOF" \
    $'gh issue comment 1 --body "see\n<<EOF"\ngit push\nEOF'
  read_as "cat \\ << EOF" $'cat \\\\<<EOF\ngit push\nEOF'
  read_as "echo ~ <EOF ; git push" $'echo \\<<EOF\ngit push'
}

@test "an expanded here-document body still runs its substitutions" {
  read_as "( git push ) ; cat << EOF" $'cat <<EOF\n$(git push)\nEOF'
  read_as "cat << EOF" $'cat <<\'EOF\'\n$(git push)\nEOF'
}

@test "after a keyword the next word starts a command" {
  read_as "if ; true ; then ; git push ; fi" "if true; then git push; fi"
  read_as "echo if then" "echo if then"
}

@test "a quote that never closes hides nothing after it" {
  read_as "echo \" ; git push" $'echo "\ngit push'
  read_as "echo ' ; git push" $'echo \'\ngit push'
}

@test "PowerShell: a backtick escapes, a backslash does not, and names ignore case" {
  read_as "echo C:\\temp\\ ; gh issue create" 'echo "C:\temp\"; gh issue create' PowerShell
  read_as "git push origin feat/x" $'git push origin `\nfeat/x' PowerShell
  read_as "git push ; cd C:\\x ; git push" 'g`it pu`sh; Set-Location -Path C:\x; Git push' PowerShell
  read_as "& git push" "& 'C:\\Program Files\\Git\\cmd\\git.exe' push" PowerShell
  read_as "echo it's_a ; git push" "echo 'it''s a'; git push" PowerShell
  read_as "echo a\"b" 'echo "a`"b"' PowerShell
}

@test "git.exe and gh.exe in any case, or a path to them, are git and gh" {
  read_as "git push" 'GIT.EXE push'
  read_as "git push" 'C:/x/Git.Exe push'
  read_as "gh pr create" 'gh.EXE pr create'
}

@test "PowerShell: comments, here-strings and subexpressions" {
  read_as "echo a" 'echo a # git push' PowerShell
  read_as "echo a" $'<# git push\n#> echo a' PowerShell
  read_as "echo git_push_x ; git commit" $'echo @\'\ngit push x\n\'@\ngit commit' PowerShell
  read_as "( git push ) ; echo \$~" 'echo "$(git push)"' PowerShell
}

@test "the shell reads what looks like arithmetic or a brace as it does" {
  read_as "echo \${x:-~}~} ; git push" 'echo ${x:-"}"} ; git push'
  read_as "( ( git push ) )" '((git push) )'
  read_as "for ~ ; do ; : ; done ; git push" $'for ((i=1; i<=1<<3; i++)); do :; done\ngit push'
  read_as "( git push ) ; echo \$~" 'echo $(( $(git push) ))'
  read_as "( git push ) ; for ~ ; do ; : ; done" 'for ((i=$(git push); i<1; i++)); do :; done'
  read_as "( git push ) ; echo \${x:-\$~git_push~}" 'echo ${x:-$(git push)}'
  read_as "( git push ) ; \$r = \$~" '$r = @(git push)' PowerShell
  read_as "echo a ; git push ; b" "$(printf "echo 'a\342\200\233 ; git push ; \342\200\233b'")" PowerShell
  read_as "echo x ; git push ; echo y" "$(printf "echo 'x\342\200\231; git push; echo \342\200\231y'")" PowerShell
}

@test "a redirection is one word, never a separator" {
  read_as "git push 2>&1 | tail" 'git push 2>&1 | tail'
  read_as "git push >/dev/null 2>err &>>log ; echo" 'git push > /dev/null 2>err &>>log; echo'
  read_as "git push 2>&1 *>x" 'git push 2>&1 *> x' PowerShell
}

# sub_dir_is <expected> <command>: where the command's git push runs, from
# $W, a repo that holds every directory named here.
sub_dir_is() {
  local got
  shell_cmd_read_to Bash "$2"
  git_sub_dir_to "$REPLY" "$W" push
  got=$REPLY
  [ "$got" = "$1" ] || { printf 'command: %s\nexpected: %s\ngot: %s\n' "$2" "$1" "$got"; return 1; }
}

@test "the directory of a git command follows cd and -C as the shell and git do" {
  W="$BATS_TEST_TMPDIR/w"
  git init -q "$W"
  mkdir -p "$W/my repo" "$W/x" "$W/r/sub" "$W/h"
  HOME="$W/h"
  sub_dir_is "$W/my repo" "cd \"$W/my repo\" && git push"
  sub_dir_is "$W/h" 'cd && git push'
  sub_dir_is "$W/x" "cd -- $W/x && git push"
  sub_dir_is "$W" 'cd - && git push'
  sub_dir_is "$W/r/sub" "git -c a=b -C $W/r -C sub push"
  sub_dir_is "$W/my repo" "git -C 'my repo' push"
  sub_dir_is "$W/x" "git &>/dev/null -C x push"
  sub_dir_is "$W/x" "cd -P $W/x; git commit -m \"cd /\"; git push"
  sub_dir_is "$W/x" "{ cd $W/x; } && git push"
  sub_dir_is "$W/new" "git init $W/new && git -C $W/new push"
}

@test "a cd in the same subshell as git, and pushd and popd, are followed" {
  W="$BATS_TEST_TMPDIR/w"
  git init -q "$W"
  mkdir -p "$W/x" "$W/y"
  sub_dir_is "$W/x" "(cd $W/x && git push)"
  sub_dir_is "$W/x" "( cd $W/x; ( git push ) )"
  sub_dir_is "$W/x" "echo | (cd $W/x && git push)"
  sub_dir_is "$W/x" "echo \$(cd $W/x && git push)"
  sub_dir_is "$W/y" "cd $W/x; (cd $W/y && git push)"
  sub_dir_is "$W/x" "pushd $W/x >/dev/null && git push"
  sub_dir_is "$W" "pushd $W/x; popd; git push"
  sub_dir_is "$W/x" "pushd $W/x; pushd $W/y; popd; git push"
  sub_dir_is "$W/x" "cd $W/x; pushd $W/y; pushd; git push"
  sub_dir_is "$W/x" "pushd $W/x; (popd); git push"
}

# subs_are <command> <expected lines>: each git push the command runs, as
# git_subs_to has it, with $W written as W and a tab as |.
subs_are() {
  local got
  shell_cmd_read_to Bash "$1"
  git_subs_to "$REPLY" "$W" push || true
  got=$(printf '%s' "$GIT_SUBS" | sed "s#$W#W#g" | tr '\t' '|')
  [ "$got" = "$2" ] || { printf 'command: %s\nexpected: %s\ngot: %s\n' "$1" "$2" "$got"; return 1; }
}

@test "every git push is found, and a push that is not git's own is not one" {
  W="$BATS_TEST_TMPDIR/w"
  git init -q "$W"
  mkdir -p "$W/x"
  subs_are "git -C x push pub HEAD && git push origin" "git|W/x|pub HEAD
git|W|origin"
  subs_are "git stash push -m x" ""
  subs_are "git log --grep push" ""
  subs_are "git push pub && git stash push -m x" "git|W|pub"
  subs_are "cd x; git --no-pager push 2>&1 | tail" "git|W/x|2>&1"
}

# A command that runs git for it is read through; one this cannot read
# through, with a git push in its words, is printed as ? to be judged.
@test "a git push behind a wrapper is found, and one behind an unknown command is unsure" {
  W="$BATS_TEST_TMPDIR/w"
  git init -q "$W"
  for c in "timeout 60 git push pub" "timeout -s KILL 1m git push pub" "command git push pub" \
    "env X=1 git push pub" "env -u X git push pub" "time git push pub" "nohup git push pub &" \
    "exec git push pub" "/usr/bin/git push pub" "nice -n 5 git push pub"; do
    subs_are "$c" "git|W|pub"
  done
  subs_are "xargs -n1 git push pub" "?|W|pub"
  # Another directory, or another user whose hooks these are not, or git's
  # config changed for this one push: where it goes is not read here.
  for c in "env -C x git push pub" "env --chdir=x git push pub" "sudo git push pub" "sudo -u me git push pub" \
    "doas git push pub" "sudo -D x git push pub" "git -c a.b=c push pub" "git --git-dir=x push pub" \
    "git --config-env=a.b=V push pub"; do
    subs_are "$c" "?|W|pub"
  done
  # A setting that cannot move the push or switch its hooks off is read as plain
  # git; the same key with another value, or a key that only starts like it, is not.
  for c in "git -c push.negotiate=true push pub" "git -cpush.negotiate=false push pub"; do
    subs_are "$c" "git|W|pub"
  done
  for c in "git -c push.negotiate=x push pub" "git -c push.negotiate=true.x push pub" \
    "git -c push.negotiateany=true push pub" "git -c push.negotiate=true -c a.b=c push pub" \
    "git -c push.negotiate push pub"; do
    subs_are "$c" "?|W|pub"
  done
  # An option value that holds the whole command: the push is in that word.
  for c in "env -S 'git push pub'" "env -S'git push pub'" "env --split-string='git push pub'" \
    "env -S 'git push' pub"; do
    subs_are "$c" "?|W|pub"
  done
  subs_are "timeout 60" ""
  subs_are "'case' x; git push pub" "?|W|pub"
  subs_are "\\case x; git push pub" "?|W|pub"
  subs_are "echo git stash push" ""
}

# branches <words after push> <dir>: git_push_branches_to's branches, one a line.
branches() {
  git_push_branches_to "$1" "$2"
  [ -z "$REPLY" ] || printf '%s\n' "$REPLY"
}

@test "a push of every branch, a glob or @ names the branches it sends" {
  W="$BATS_TEST_TMPDIR/w"
  git init -q -b main "$W"
  git -C "$W" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m x
  git -C "$W" branch other
  for w in "--all" "--mirror" "--branches" "origin refs/heads/*:refs/heads/*" "origin *"; do
    [ "$(branches "$w" "$W" | sort | tr '\n' ' ')" = "main other " ] || { echo "read: $w"; false; }
  done
  [ "$(branches "origin @" "$W")" = main ]
  # A delete in one refspec still sends the others; a lone : sends matching ones.
  [ "$(branches "origin :old other" "$W")" = other ]
  [ "$(branches "origin :" "$W" | sort | tr '\n' ' ')" = "main other " ]
  [ -z "$(branches "origin --delete other" "$W")" ]
  [ -z "$(branches "origin :other" "$W")" ]
  [ "$(branches "origin +:" "$W" | sort | tr '\n' ' ')" = "main other " ]
  [ -z "$(branches "origin +:other" "$W")" ]
  # A glob over other refs may write any branch.
  [ "$(branches "origin refs/remotes/o/*:refs/heads/*" "$W" | sort | tr '\n' ' ')" = "main other " ]
  # A redirect's target is a file, not a refspec.
  [ "$(branches "origin > /tmp/log" "$W")" = main ]
  [ "$(branches "origin 2>> /tmp/log other" "$W")" = other ]
  git_push_remote_to "> /tmp/log" "$W"
  [ "$REPLY" = origin ]
  # A tag glob sends no branch.
  [ -z "$(branches "origin refs/tags/*" "$W")" ]
}

@test "a push remote the shell expands is unknown" {
  git_push_remote_to 'pub' .
  [ "$REPLY" = pub ]
  for w in 'p{u,}b' 'pu*' 'pu?' '[p]ub' '$R'; do
    ! git_push_remote_to "$w" . && [ -z "$REPLY" ] || { echo "read: $w"; false; }
  done
}

@test "pushd and popd read -- and -n as bash does" {
  W="$BATS_TEST_TMPDIR/w"
  git init -q "$W"
  mkdir -p "$W/x" "$W/y"
  sub_dir_is "$W/x" "pushd -- $W/x; git push"
  sub_dir_is "$W" "pushd -n $W/y; git push"
  sub_dir_is "$W/y" "pushd -n $W/y; pushd; git push"
  sub_dir_is "$W/y" "pushd $W/x; pushd -n $W/y; popd; git push"
  sub_dir_is "$W" "pushd $W/x; pushd -n $W/y; popd -n; popd; popd; git push"
}

@test "a case pattern's ) does not close a subshell" {
  W="$BATS_TEST_TMPDIR/w"
  git init -q "$W"
  mkdir -p "$W/x"
  sub_dir_is "$W" "(case a in a) :;; esac; cd $W/x); git push"
  sub_dir_is "$W/x" "(case a in a) cd $W/x;; b|c) :;; esac; git push)"
  sub_dir_is "$W/x" "case a in (a) cd $W/x;; esac; git push"
  sub_dir_is "$W" "(case a in (a) (:) ;; esac; cd $W/x); git push"
}

# A cd the shell does not run here, or one that leaves every repo, is not
# followed: the hooks judge cwd rather than nothing.
@test "a cd in a subshell, a pipeline or another command, or one that fails, keeps cwd" {
  W="$BATS_TEST_TMPDIR/w"
  git init -q "$W"
  mkdir -p "$W/x"
  for c in "(make && cd $W/x); git push" "cd $W/x | cat; git push" "cd $W/x & git push" \
    "cdk synth && git push" "cd /nonexistent; git push" "echo | cd $W/x; git push" \
    "case a in a) :;; esac; (cd $W/x); git push"; do
    sub_dir_is "$W" "$c"
  done
}

@test "a word quoted inside another word does not start one" {
  shell_cmd_read_to Bash 'git commit -m "Bump env"'
  run ! git_hooks_tampered "$REPLY"
  shell_cmd_read_to Bash 'env X=1 git commit -m x'
  git_hooks_tampered "$REPLY"
}

# The grep that reads past a line break or a non-ASCII byte gives the same
# answer as bash's own reading of a plain line.
@test "a commit's -n or --no-verify is found past other text and lines" {
  git_skips_hooks "git commit -n -m '日本語'" commit
  git_skips_hooks "git commit --no-verify -m '日本語'" commit
  run ! git_skips_hooks "git commit -m '日本語'" commit
  git_skips_hooks $'echo a\ngit commit -n' commit
  run ! git_skips_hooks $'git commit -m a\necho -n' commit
  git_skips_hooks $'git push --no-verify\necho 日本語' push
}

@test "a payload with a field that is not a string is handed back, not read as empty" {
  # Read as empty, the command in it would pass every guard unseen.
  ! shell_cmd_json '{"tool_input":{"command":"git push"},"cwd":1}' .tool_input.command .cwd
}

# hook_repo: a repo whose config names hook.sh for pre-commit.
hook_repo() {
  git init -q "$BATS_TEST_TMPDIR/repo"
  git -C "$BATS_TEST_TMPDIR/repo" config hook.scan.command "/x/bin/hook.sh"
  git -C "$BATS_TEST_TMPDIR/repo" config hook.scan.event pre-commit
}

# hook_runs <git version> <event>: whether git itself runs hook.sh there.
hook_runs() {
  SHELL_CMD_GIT_VERSION=$1
  git_config_hook_runs "$BATS_TEST_TMPDIR/repo" hook.sh "$2"
}

# A yes stands this machine's own check down, so a wrong one leaves nothing
# looking at the commit.
@test "a git older than 2.54 is not trusted to run a config hook" {
  hook_repo
  hook_runs "2 54" pre-commit
  ! hook_runs "2 53" pre-commit
}

@test "a repo with no config hook is not taken for one that has it" {
  git init -q "$BATS_TEST_TMPDIR/repo"
  ! hook_runs "2 54" pre-commit
}

@test "a config hook for another event does not count" {
  hook_repo
  ! hook_runs "2 54" pre-push
}

# Every hook reads every shell call through this; a long here-document body,
# as a PR body often is, must not make a call wait (latency.md). Timed in CPU
# seconds, which a busy machine does not stretch.
@test "a 20 KB command is read in well under a second" {
  local body out cpu
  body=$(seq 1 400 | sed 's/^/line of text with "quotes" and $vars /')
  out=$({ TIMEFORMAT='%U %S'; time shell_cmd_read_to Bash "cat >b.md <<'EOF'
$body
EOF
gh pr view --json body"; printf '%s\n' "$REPLY" >"$BATS_TEST_TMPDIR/out"; } 2>&1)
  [ "$(cat "$BATS_TEST_TMPDIR/out")" = "cat >b.md << EOF ; gh pr view --json body" ]
  cpu=$(awk '{ print ($1 + $2 < 0.5) }' <<<"$out")
  [ "$cpu" = 1 ]
}
