# Cloud session scope

Only the `~/.claude` entries of these dotfiles are linked here. `bin/mklink.sh`
did not run, and this container has no Homebrew.

★The Bash tool runs zsh here, so an unquoted glob in an option value
(`--include=*.ts`) dies with `no matches found` before the command runs. Quote
it.

## Git identity

Commits here are already authored as the owner: `bin/link_git_identity.sh`
includes `.gitconfig.agent`, which sets `[author]` only. The committer stays the
platform's, whose address its signing key is registered to.

⚠️ **Never pass `-c user.name=… -c user.email=…` or run `git config user.*`.**
`user.*` sets the committer too, so the commit loses its Verified mark and the
platform's Stop hook blocks the turn asking for an `--amend --reset-author` —
the history rewrite that is off-limits once a branch might be shared. If
`git log -1 --format=%ae` is not the owner's noreply address, the setup said
`MISS git identity`; set the author alone with `-c author.name=… -c author.email=…`.

## A screen for GUI apps

To see or drive a Linux GUI app (Electron, Tauri, Qt, a desktop build of a
cross-platform app), run `~/dotfiles/bin/virtual_desktop.sh start`: a virtual
display you type into and click with `xdotool` and capture with `shot FILE`.
No VM is needed. A web page needs none of this — Playwright is already here.
