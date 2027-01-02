# Keybindings

Upper layers intercept keys first.

---

## Text editing (every app except the terminal)

Source:
- Mac: `hammerspoon/init.lua`, the rest macOS built-in
- Windows: `windows/autohotkey/mac-keys.ahk`

Same keys on both.

| Key | Action |
|-----|--------|
| ⌥+B / F | Word backward / forward |
| ⌃+W | Delete word backward |
| ⌥+D | Delete word forward (Windows only) |
| ⌃+/ | Undo |
| ⌃+A / E | Beginning / end of line |
| ⌃+B / F | Character backward / forward |
| ⌃+P / N | Line up / down |
| ⌃+H / D | Delete character backward / forward |
| ⌃+K | Delete to end of line |
| ⌘+A/C/F/N/P/R/S/T/V/W/X/Z | Select all, copy, find, new, print, reload, save, new tab, paste, close, cut, undo |
| ⌘+⇧+Z / T | Redo / reopen closed tab |
| ⌘+1~9 | Select tab 1~9 |

On Windows these work outside text fields too; close tabs with ⌘+W.

---

## Screenshots

Source:
- Mac: CleanShot X, in-app (`LAVA*` keys of `pl.maketheweb.cleanshotx`); every capture
  goes to the clipboard and `~/Pictures/Screenshots` (`bin/setup_macosx.sh`)
- Windows: ShareX, `HotkeysConfig.json` under `%USERPROFILE%`

| Mac (CleanShot X) | Windows (ShareX) | Action |
|-------------------|------------------|--------|
| ⌃+⌘+⇧+4 | same | Region → annotate → clipboard |
| ⌘+⇧+2 | — | Region → pin on screen |
| ⌘+⇧+4 | Ctrl+PrintScreen (clipboard + file) | Region |
| ⌘+⇧+3 | PrintScreen (clipboard + file) | Full screen |
| ⌘+⇧+4, then Space | Alt+PrintScreen (clipboard + file) | Active window |
| ⌘+⇧+5 | Shift+PrintScreen; Ctrl+Shift+PrintScreen as GIF | Screen recording |

### Annotating (after a screenshot)

Source:
- Mac: CleanShot X defaults
- Windows: ShareX, `ApplicationConfig.json` (`ImageEditorOptions.ToolbarItems`); ⌘+⇧+C via `windows/autohotkey/mac-keys.ahk`

Same keys on both.

| Key | Action |
|-----|--------|
| R | Rectangle (outline) |
| A | Arrow |
| P | Pixelate (CleanShot: Redaction) |
| C | Step counter (1, 2, 3…) |
| T | Text |
| ⌘+⇧+C | Copy and close (Enter also works on Windows) |

---

## Translation (Mac only)

Source:
- `hammerspoon/translate.lua`, which runs `hammerspoon/translate.py` (Claude API)

| Key | Action |
|-----|--------|
| ⌃+⌘+⇧+D | Translate the selection into a popup by the mouse: Japanese → English, anything else → Japanese. The popup's ⚙ sets another own language in place of Japanese |
| ⌃+⌘+⇧+S | Summarize the selection in your own language, whatever it is and wherever it is. Translation (⌃⌘⇧D) never adds a summary |
| ⌃+⌘+⇧+L | Region → translate the text in it |
| ⌃+⌘+⇧+W | The written job the selection needs, into the same popup, guessed with no menu: in a text field 清書 (rough notes → a message in your own voice), a message in a chat app or Mail 返信案 (a reply in your voice), anything else 要約 (summary in your own language). The popup's tabs rerun the same text as any other job: 誤字チェック (typos only), 図解 (a diagram, copied as an image), 翻訳 too, and ⌃⌘⇧D's popup has them as well. Your voice comes from `~/.local/share/desktop-translate/style.md`; without it 清書 is plain and polite, and 返信案 asks for the file |
| ⌥+click ⧉ | In a 返信案 or 要約 popup: copy the Markdown as it came, instead of rich text (pastes as bold and bullets) with plain text (・ bullets) |
| Drag the header | Move the popup |

---

## Curtain (Mac / Windows)

Source:
- Mac: `hammerspoon/Spoons/Curtain.spoon`, end times from the ⏳ menu bar item, Caps Lock+T or the `hammerspoon://curtain` link
- Windows: `windows/autohotkey/curtain.ahk`, end times from the tray icon's 暗い幕 menu

| Key | Action |
|-----|--------|
| 1–4 | Go on: 1 / 2 / 3 = 5 / 10 / 15 more minutes on the main task, 4 = a side track, 5 minutes to wrap it up. The curtain lifts and comes back after that while the machine is in use; the choice goes to the log as your estimate. Works for the first two lifts of an end you chose; not in the first 3 s after the curtain comes up (0.5 s if nothing was typed or moved in the second before) |
| Esc held 5 s | Needed before 1–4 from the third lift of the same end, and from the first lift of the nightly end (5 s longer for each lift, up to 30 s). Releasing Esc and holding it again lifts without a choice, for 5 minutes. Every other key is swallowed while the curtain is up |
| Enter | The work is done: the curtain goes at once and the end is removed, so it does not come back; logged as done. Only for an end you chose, not the daily one or one an AI set. Not for its first 3 s if you typed or moved the mouse in the second before the curtain came up (else 0.5 s); a press then shows how many seconds are left (Mac) |
| type `exit` | Lift the curtain at once, a way out if it goes wrong, written small at the bottom of the curtain; logged as 非常口 and counted like any lift |
| Caps Lock+T | Set the end from the keyboard (Caps Lock is the Hyper key, ⌃⌥⇧⌘): type minutes (25) or a time (1230, 945), arrows and Enter; empty, it offers 2–25 minutes (the ⏳ menu's 分か時刻を打つ…). After a ⏳ menu click it says this key for 2 seconds, until the key has been used 5 times (`hammerspoon/nudge.lua`). A launcher such as Raycast opens the same picker with the link `hammerspoon://curtain`. Neither works while the curtain is up |
| Caps Lock+Enter | The work is done before the curtain (Mac): the end you chose, or a paused one, is removed and logged as done with how early it was (also in the ⏳ menu as 終わった) |
| ⌃⌥⌘F | Start or end focus, which dims every app but the one in front until the end time (also in the ⏳ menu); needs an end time set |
| peekKey (opt-in, e.g. Caps Lock+R) | Show the time left beside the pointer for 4 seconds (Mac). Off unless `peekKey` is set in `~/.hammerspoon.local` |

## AI guide overlays (Mac only)

An AI may only bring the curtain sooner; an end it set has no Enter (done) and no ⏸ pause, only the Esc hold and `exit`.

Source: `hammerspoon/Spoons/Guide.spoon` — arrows, marks (each with an optional one-shot movement to catch the eye), numbered steps, an enlarged copy of a small target, dimming and messages an AI draws through `guide_mcp.py`; the 👁 menu bar item is there while any is up

| Key | Action |
|-----|--------|
| ⌃⌥⌘Esc | Clear every AI overlay and refuse new ones for 30 minutes (🔕 in the menu bar; its menu lifts the mute) |
| Switch app | Ends a spotlight that dims everything but one app |
| Move the pointer to the lit target | Ends a focus that dims everything but the pointer and one target |
| Click | Closes a message; on a question, a button answers it and × closes it unanswered |

---

## Terminal (intercepts before tmux)

Source:
- Mac: `config/ghostty/config`
- Windows: `windows/autohotkey/mac-keys.ahk`, `windows/windows-terminal/keybindings.json`

Mac: Ghostty. Windows: Windows Terminal. Same keys on both.

| Key | Action |
|-----|--------|
| ⌘+V | Paste; built into Ghostty, mapped by AutoHotkey, where selecting copies in place of ⌘+C (Windows only) |
| ⌘+1~9 | tmux window 1~9 (sends ESC+1~9) |
| ⌘+⌥+← / → | Previous / next tmux window |
| ⌘+⌥+↑ / ↓ | Previous / next tmux session |
| ⇧+Enter / ⌥+Enter | Newline in Claude Code (Windows only) |
| ¥ | Insert `\` (Mac only) |
| ⌃+⌥+[ / ] | Send as CSI u, for tmux's float top-left / top-right quarter (Mac only) |
| ⌃+⌥+' / \ | Send as CSI u, for tmux's float bottom-left / bottom-right quarter (Mac only) |
| ⌃+⌥+; / - | Send as CSI u, for tmux's float larger / smaller (Mac only) |

- Mac: ⌥ is Meta; ⌥+0~5 go to AeroSpace.
- Windows: at a shell prompt, Shift/Alt+Enter run the command. F11 is fullscreen.

---

## Apps (Mac / Windows)

Source:
- Mac: built in
- Windows: `windows/autohotkey/app-keys.ahk`

| Key | Action |
|-----|--------|
| ⌘+Q | Quit app (Windows: close the front window; not in games or borderless full screen) |
| ⌘+H | Hide app (Windows: minimize all of its windows) |
| ⌘+M | Minimize |

---

## macOS (Mac only)

| Key | Action |
|-----|--------|
| ⌘+Tab | Switch apps |
| ⌘+` | Switch windows within app |
| ⌘+Space | Spotlight |
| ⌘+W | Close window |
| ⌃+Left / Right | Switch spaces |
| ⌃+Up | Mission Control |
| ⌃+Down | Application windows |

---

## Launcher

Source:
- Mac: Raycast, in-app; `hammerspoon/quick_term.lua` for Caps Lock+X; `hammerspoon/app_toggle.lua` for Ctrl+1..3 (give Raycast no Ctrl+1..3 hotkey, or it takes the key first and the key is not counted)
- Windows: PowerToys Command Palette and Advanced Paste, AutoHotkey (`windows/autohotkey/mac-keys.ahk`) for Ctrl+1..3, in-app

| Key | Action |
|-----|--------|
| Ctrl+Space | Open launcher |
| ⌃⌘+V | Clipboard history (Windows: Advanced Paste) |
| ⌘+⇧+V | Paste clipboard history items one by one (Mac only, Paste Sequentially) |
| ⌃⌘+C | Snippets (Mac only) |
| Ctrl+1 | Bring Chrome to the front, starting it if needed; hide it if already in front |
| Ctrl+2 | Bring the terminal to the front, starting it if needed (Mac: Ghostty, Windows: Windows Terminal); hide it if already in front |
| Ctrl+3 | Bring the Claude desktop app to the front, starting it if needed; hide it if already in front |
| Ctrl+. | Toggle Raycast Notes (Mac only) |
| ⌃⌘+H | Search Chrome history (Mac only) |
| Caps Lock | Hyper Key: ⌃⌥⇧⌘ (Mac only) |
| Caps Lock+X | Open a small shell window right by the pointer, kept above other apps, with the clipboard typed in but not run when it is one line of up to 300 characters (Mac only); exit or ⌘W closes it |

---

## Window management (Mac / Windows)

Source:
- Mac: Rectangle, in-app (`defaults read com.knollsoft.Rectangle`)
- Windows: `windows/autohotkey/mac-keys.ahk`

Same physical keys on both: Command on the Mac keyboard arrives as Win on Windows.

| Key | Action |
|-----|--------|
| ⌃⌘+A / D | Left / right half |
| ⌃⌘+K / J | Top / bottom half |
| ⌃⌘+[ / ] | Top-left / top-right quarter |
| ⌃⌘+' / \ | Bottom-left / bottom-right quarter |
| ⌃⌘+F | Maximize |
| ⌃⌘+S | Center |
| ⌃⌘+X | Center half |
| ⌃⌘+; / - | Larger / smaller |
| ⌃⌘+O | Restore |
| ⌃⌘+G | Next display |
| ⌃⌘+←/↓/↑/→ | Move to left / bottom / top / right edge (keeps size) |

Repeat a half / quarter key to cycle ½ → ⅔ → ⅓ (quarters grow horizontally).
On Windows, restore history lasts until restored or AutoHotkey exits. Larger/smaller uses 10% of the work area.

---

## AeroSpace (Mac only, intercepts before apps)

Source:
- `.aerospace.toml`

| Key | Action |
|-----|--------|
| ⌥+h/j/k/l | Focus window left / down / up / right |
| ⌥+⇧+h/j/k/l | Move window left / down / up / right |
| ⌥+1~5 | Switch to workspace 1~5 |
| ⌥+⇧+1~5 | Move window to workspace 1~5 |
| ⌥+Tab | Workspace back and forth |
| ⌥+⇧+Tab | Move workspace to next monitor |
| ⌥+/ | Layout: tiles (horizontal/vertical) |
| ⌥+, | Layout: accordion (horizontal/vertical) |
| ⌥+- | Resize -50 |
| ⌥+= | Resize +50 |
| ⌥+F / ⌥+⇧+F | Fullscreen |
| ⌥+0 | Reset layout (flatten workspace tree) |
| ⌥+⇧+; | Enter service mode |

### Service mode (⌥+⇧+;, then...)

| Key | Action |
|-----|--------|
| Esc | Reload config, back to main mode |
| R | Reset layout (flatten workspace tree), back to main mode |
| F | Toggle floating/tiling layout, back to main mode |
| Backspace | Close all windows but current, back to main mode |
| ⌥+⇧+T | Tile all windows in focused workspace, back to main mode |
| ⌥+⇧+F | Float all windows in focused workspace, back to main mode |
| ⌥+⇧+h/j/k/l | Join with window left / down / up / right, back to main mode |
| Down / Up | Volume down / up |
| ⇧+Down | Mute (volume set 0), back to main mode |

---

## tmux (prefix: C-t)

Source:
- `.tmux.conf`

### Windows / sessions (no prefix)

| Key | Action |
|-----|--------|
| ⌘+1~9 | Switch to window 1~9 |
| ⌥+T (M-t) | New window |
| ⌥+←/→ (or ⌥⌘+←/→) | Previous / next window |
| ⌥+↑/↓ (or ⌥⌘+↑/↓) | Switch to previous / next session |

### Panes (no prefix)

| Key | Action |
|-----|--------|
| ⌥⌘+h/j/k/l | Select pane left / down / up / right |
| ⌥+Z (M-z) | Toggle pane zoom (🔍 in window status while zoomed) |
| Mouse wheel | Scroll pane / enter copy-mode; scrolling to the bottom exits it |

### With prefix (C-t)

While the prefix is held, status-right shows `? help  v hunk  t shell`.

| Key | Action |
|-----|--------|
| prefix + C-t | Jump back to the last window (double-tap the prefix) |
| prefix + C-b | Send the prefix through to a nested tmux |
| prefix + Right | Join pane to next window |
| prefix + Left | Join pane to previous window |
| prefix + m | Mark pane |
| prefix + M | Move marked pane here (join-pane) |
| prefix + Space | Cycle layout |
| prefix + h, prefix + j, prefix + k, prefix + l (or prefix + C-h, prefix + C-j, prefix + C-k, prefix + C-l) | Select the pane left / below / above / right |
| prefix + H, prefix + J, prefix + K, prefix + L | Resize the pane by 5 left / down / up / right (repeatable) |
| prefix + \|, prefix + % | Split right, same cwd |
| prefix + -, prefix + " | Split below, same cwd |
| prefix + _ | Split below across the whole window, same cwd |
| prefix + c | New window, same cwd |
| prefix + C-n, prefix + C-p | Next / previous window |
| prefix + <, prefix + > | Swap the window with the previous / next one (repeatable) |
| prefix + r | Reload ~/.tmux.conf |
| prefix + R | Reload ~/.tmux.conf, with a message |
| prefix + e | Toggle synchronize-panes (⚠ SYNC in status-right while on) |
| prefix + b | Toggle status bar (screen sharing) |
| prefix + t | Throwaway shell in a popup (floating pane on tmux 3.7+) |
| prefix + G | Pick a ghq repo in a popup (same list as `g`); go to its pane, or open a shell window there |
| prefix + a | New Claude Code session in a floating pane, same cwd (tmux 3.7+) |
| prefix + A | Same, but forking this pane's Claude Code session |
| prefix + v | `hunk diff --watch` in a split to the right, same cwd |
| prefix + V | The same, for the whole branch since it left main (commits too) |
| prefix + f | fzf switcher across all panes of all sessions: Claude Code waiting on you (⏳) first, then finished (✳), then most recent |
| prefix + F | tmux-fzf: fzf menu for sessions/windows/panes (switch, rename, kill, etc.) |
| prefix + \ (or prefix + Enter) | tmux-menus: open popup menu (session/window/pane actions); split right across the whole window until the plugin is installed |
| prefix + ? | tmux-which-key: menu of tmux commands |
| prefix + Ctrl-s | Save session state, incl. Claude Code (auto every 15 min) |
| prefix + Ctrl-r | Restore the last saved session state |
| prefix + y | extrakto: pick a word/path/url/line from scrollback (Tab copies, Enter inserts) |
| prefix + Y | Copy the last command's whole output to the clipboard |
| prefix + u | Copy mode at the start of the last command's output |
| prefix + Tab / ⇧+Tab | Fuzzy-pick a window / session (tmux 3.8+ default binding) |
| prefix + g, then 1–4 / arrows | Move the floating pane to a corner / edge; ⌥ also resizes it (tmux 3.8+ default binding) |
| prefix + * | New floating pane (tmux 3.7+ default binding) |

### Floating pane (no prefix, tmux 3.8+)

Rectangle's keys with ⌃⌥ in place of ⌃⌘, for the active floating pane. On a tiled pane they reach the program.

| Key | Action |
|-----|--------|
| ⌃⌥+A / D | Left / right half; again for ⅔, then ⅓ |
| ⌃⌥+K / J | Top / bottom half; again for ⅔, then ⅓ |
| ⌃⌥+[ / ] | Top-left / top-right quarter |
| ⌃⌥+' / \ | Bottom-left / bottom-right quarter |
| ⌃⌥+F | Maximize |
| ⌃⌥+S | Center (keeps size) |
| ⌃⌥+X | Center half |
| ⌃⌥+; / - | Larger / smaller |
| ⌃⌥+←/↓/↑/→ | Move to left / bottom / top / right edge (keeps size) |

### Copy mode (vi)

| Key | Action |
|-----|--------|
| v | Begin selection |
| y | Copy to clipboard and exit |
| [ | Jump to previous prompt |
| ] | Jump to next prompt |
| WheelUpPane | Scroll up 3 lines |
| WheelDownPane | Scroll down 3 lines |

---

## zsh

Emacs keybindings.

Source:
- `.zshrc`

| Key | Action |
|-----|--------|
| ⌃+R | History search (fzf; wrapped full-command preview) |
| ⌃+T | File picker (fzf; bat preview; ⌃+O opens in editor) |
| ⌃+G | livegrep (interactive ripgrep → open in editor) |
| ⌃+X ⌃+N | Snippet search → insert |
| ⌃+X ? | Keybinding cheatsheet (keeps the line being edited) |
| ⌃+\ | Undo |
| ⌃+A / E | Beginning / end of line |
| ⌃+W | Delete word backward |
| ⌃+U | Clear line |
| ⌃+L | Clear screen |
| ⌥+B / F | Move word backward / forward |
| ⌥+D | Delete word forward |

### Abbreviations (Space / Enter, command position only)

Source:
- `config/zsh/abbr.zsh`

| Word | Expands to |
|------|------------|
| `ag` | `rg` |
| `ci` | `git commit -a -v` |
| `co` | `git checkout` |
| `di` | `git diff` |
| `ga` | `git add` |
| `gau` | `git add -u` |
| `glg` | `git log --graph` (with color/format) |
| `gr` | `git grep` |
| `lo` | `git log -p` |
| `mysql` | `mysqlsh` |
| `pu` | `git pull` |
| `st` | `git status` |

### Shell helpers

Source:
- `.zshrc`

| Command | Action |
|---------|--------|
| `g [query]` | Jump to a ghq-cloned repo (fzf; most visited first, by zoxide; README preview) |
| `w [query]` | Jump to a git worktree (fzf) |
| `W <type>/<short-desc>` | New worktree for that branch off the default branch, and cd into it |
| `c` | Switch Kubernetes context (`kubectx`) |
| `temp [prefix]` | cd into a fresh scratch directory under `~/tmp` |
| `snip add [note]` | Save the previous command as a snippet; bare `snip` edits them |
| `keys [query]` | Search these tables (same as ⌃+X ?) |
| `dotfiles-ship` | Push, open a PR, auto-merge, wait for merge, then switch back to `main` |

---

## Neovim (leader: Space)

Source:
- `config/nvim/lua/kimoto/keymaps.lua`
- `config/nvim/lua/kimoto/plugins/*.lua`

Hold a prefix and which-key shows the rest.

### Windows / buffers / tools

| Key | Action |
|-----|--------|
| ⌃+h/j/k/l | Move between windows |
| Space+1~6 | Go to buffer 1~6 |
| Space+n / p | Next / previous buffer |
| Tab / ⇧+Tab | Cycle buffers (bufferline) |
| ⌃+o / ⌃+i | Jump back / forward (jumplist) |
| Space+e | Toggle file tree (nvim-tree) |
| Space+t | Toggle terminal (toggleterm) |
| ⌃+Space | Normal mode: toggle terminal / insert mode: trigger completion |
| Esc | Clear search highlight |

### Telescope

| Key | Action |
|-----|--------|
| Space+ff | Find files |
| Space+fg | Live grep |
| Space+fb | Buffers |
| Space+fh | Help tags |
| Space+fr | Frecency (recent files) |
| Space+fo | Previously opened files (oldfiles) |
| Space+fs | Changed files (git status) |
| Space+fl | Reopen the last picker (resume) |

### LSP / completion

| Key | Action |
|-----|--------|
| gd / gy / gi | Definition / type definition / implementation |
| grn / gra / grr | Rename / code action / references (nvim builtin) |
| K | Hover (nvim builtin) |
| ⌃+Y (insert) | Accept the selected completion (the menu opens as you type) |
| ⌃+N / ⌃+P (insert) | Next / previous completion |
| Tab / ⇧+Tab (insert) | Next / previous snippet placeholder (LuaSnip or LSP snippet) |

### Diagnostics (trouble)

| Key | Action |
|-----|--------|
| Space+xx | Diagnostics, whole workspace |
| Space+xb | Diagnostics, this buffer |
| Space+xq | Quickfix list |
| Space+xl | Location list |

### Yank ring (yanky)

| Key | Action |
|-----|--------|
| p / P / gp / gP | Put (ring-aware) |
| ⌃+p / ⌃+n | Cycle older / newer yank after a put |

### Debug (nvim-dap)

| Key | Action |
|-----|--------|
| F5 | Continue |
| F9 | Toggle breakpoint |
| F10 / F11 / ⇧+F11 | Step over / into / out |
| Space+du | Toggle dap-ui |
| Space+dr / Space+dl | Open REPL / run last |
| Space+lp | Set log point |

### Plugin defaults worth knowing

| Key | Action |
|-----|--------|
| gcc / gc{motion} | Toggle comment (Comment.nvim) |
| ys / cs / ds | Add / change / delete surround (vim-surround) |
| ( [ { " ' | Auto-close (nvim-autopairs) |
| Space+j | Jump to definition (any-jump) |
