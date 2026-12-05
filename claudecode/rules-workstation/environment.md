# Environment

Quirks `bin/mklink.sh` creates on every machine it ran on. Machine-specific rules belong in another repo's `~/.claude/rules/` entry; project rules in that project's `CLAUDE.md`.

## Shadowed commands

`.zshrc` replaces these where the tool is installed, and the Bash tool inherits them. Use `command <cmd>`, which bypasses aliases *and* functions, or an absolute path. ⚠️ Where it is not — a container, a machine mid-bootstrap — the real command runs, so neither state is safe to assume.

| Typed | Actually | Symptom |
|---|---|---|
| `curl` | curlie | flag values parsed as data — GET turns into POST; `-sI` prints nothing |
| `cat` | bat | `cat -v` → `unexpected argument` |
| `ls` | eza — a **function**, so `alias ls` shows nothing | `ls -t f` → `invalid value for --time` |
| `ping` | gping | `ping -c 5 <host>` → usage text, no ping |
| ★`dig` | doggo | ⚠️**Wrong answer, not an error.** `dig +short <host>` queries the literal host `+short` → root SOA with `STATUS: NXDOMAIN`, which reads as "DNS is down". No `+time=`/`+tries=`, no `;; Query time:` line. |
| `cd` | z (zoxide) | a bare name that isn't a subdirectory jumps to a remembered directory, exit 0 |
| `less` | `bat --pager=less` | |
| `top` | btop | |
| `cp` | `cp -v` | |
| `vi` | nvim | |
| `w` | a **function** | |

Checked harmless: `grep`/`egrep`/`fgrep`, `mkdir`, `mv`.

## `setopt noclobber`

`>` onto an existing file fails with `file exists:`. It fails quietly mid-pipeline and the old content survives, so a later check reads the unchanged file as "the edit wasn't needed" rather than "the edit was lost". Use `>|`, or write a temp file and `cp`.

★**`>>` is the mirror image: it fails when the file does *not* exist** (`no such file or directory`), so appending to a fresh log, or to one a `rm -f` just removed, dies on the first write. ⚠️ In a loop that redirects stderr to that same target, every error lands in the file that was never created — the loop finishes silently and reports success. Use `>>|`, or create it first with `: >| file`.

## zsh expands unquoted option values

`--include=*.ts` dies with `no matches found` before the command runs. Quote glob patterns passed as option values.

## A command this setup broke

★**When a command fails because of how this machine is set up — a cache an upgrade left stale, a tool these dotfiles expect but cannot find, a config the new version no longer reads — fix it here, then open a PR on these dotfiles (the repo `~/.zshrc` links into) that keeps it from coming back.** An issue instead, if the fix is not clear. ⚠️ Not `command <cmd>` and move on: the owner rarely types commands, so a breakage only Claude hits never gets fixed otherwise. Ask before a change that cannot be undone.
