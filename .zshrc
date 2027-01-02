#===============================================================
#    ________      _______. __    __  .______        ______
#   |       /     /       ||  |  |  | |   _  \      /      |
#   `---/  /     |   (----`|  |__|  | |  |_)  |    |  ,----'
#      /  /       \   \    |   __   | |      /     |  |
#  __ /  /----.----)   |   |  |  |  | |  |\  \----.|  `----.
# (__)________|_______/    |__|  |__| | _| `._____| \______|
#
# Author: kimoto
#===============================================================

#=====================
# base shell setup
#=====================
unlimit
limit -s
umask 022
bindkey -e

OMITTED_DIR="%(3~,%-1~/.../%1~,%~)"
# Fallback prompt; starship (loaded via sheldon) overrides this once active.
PROMPT="%n@${HOST} %{$fg[blue]%}${OMITTED_DIR}%{$reset_color%}[%!]%{%(?..$fg[red])%}%#%{$reset_color%} "

#=====================
# completion system
#=====================
# Initialized before plugins so plugin-provided compdefs register correctly.
autoload -Uz compinit
_zcompdump="${ZDOTDIR:-$HOME}/.zcompdump"
# Rebuild the dump when it's missing or out of date, otherwise load it with
# `compinit -C` to skip the security/rebuild scan. "Out of date" = some fpath
# directory is newer than the dump, i.e. a completion file was added or removed
# (which bumps the directory's mtime). This only stats the fpath directories,
# not every completion file, so it stays cheap. Bare-qualifier globs need no
# extendedglob; the `e` qualifier runs the -nt test per directory, and the
# array assignment forces the filename generation that [[ ]] would suppress.
_zcompdump_stale=( ${^fpath}(N/e['[[ $REPLY -nt $_zcompdump ]]']) )
if [[ ! -e "$_zcompdump" || $#_zcompdump_stale -gt 0 ]]; then
  compinit -d "$_zcompdump"
else
  compinit -C -d "$_zcompdump"
fi
# Compile the dump to wordcode; zsh sources the .zwc automatically when it is
# at least as new as the dump. Recompile only right after a dump rebuild.
if [[ -s "$_zcompdump" && ( ! -s "$_zcompdump.zwc" || "$_zcompdump" -nt "$_zcompdump.zwc" ) ]]; then
  zcompile "$_zcompdump"
fi
unset _zcompdump _zcompdump_stale

#=====================
# paths
#=====================
typeset -U path # 重複したパスをPATHに登録しない
typeset -U manpath
# /home/linuxbrew is added on Linux only: on macOS /home is an autofs mount,
# so even stat()ing /home/* (which the (N-/) glob does) can fire a Directory
# Services lookup — with corporate AD binding that is a network round trip per
# shell. Same reason the inherited $path is scrubbed of it off-Linux (a
# long-lived tmux server can still pass it down from an older environment).
_brew_bins=(/opt/homebrew/bin)
if [[ $OSTYPE == linux* ]]; then
  _brew_bins+=(/home/linuxbrew/.linuxbrew/bin)
else
  path=( ${path:#/home/linuxbrew/*} )
fi
path=(
  $HOME{,/.local,/.cargo,/.docker}/bin(N-/)
  ${^_brew_bins}(N-/)
  $path
)

# _evalcache (mroth/evalcache, loaded as a sheldon plugin and driven by the
# inlines in config/sheldon/plugins.toml) names its cache after the command
# line alone — nothing about the binary. So a `brew upgrade` of a cached tool
# leaves a cache that still `source`s the previous Cellar path, and every
# prompt prints "no such file or directory: .../Cellar/<tool>/<old>/bin/<tool>"
# until someone deletes the file by hand. Drop any entry the binary has
# outlived; the sheldon inlines below regenerate it on this same startup.
#
# Resolved against $_brew_bins rather than $PATH on purpose. Every tool cached
# this way is brew-installed, and a real PATH lookup that misses (the two
# entries wrapping this repo's own scripts always miss) walks all of $PATH —
# under WSL that is the inherited Windows path over the 9p mount, ~90ms each.
# This way it is one stat per Homebrew prefix per entry.
for _evalcache_file in ${ZSH_EVALCACHE_DIR:-$HOME/.zsh-evalcache}/init-*.sh(N); do
  # init-starship-init-zsh.sh -> starship
  _evalcache_cmd=${${_evalcache_file:t}#init-}
  _evalcache_cmd=${_evalcache_cmd%%-*}
  for _evalcache_bin in ${^_brew_bins}/$_evalcache_cmd(N-*); do
    [[ $_evalcache_bin -nt $_evalcache_file ]] &&
      rm -f "$_evalcache_file" "$_evalcache_file.zwc"
    break
  done
done
unset _evalcache_file _evalcache_cmd _evalcache_bin

unset _brew_bins
manpath=(
  {$HOME/.local,/opt/local,/usr/local,/usr}/share/man(N-/)
  $manpath
)

#=====================
# package managers / plugins
#=====================
# brew shellenv is not eval'd here: its output is static per machine, so it is
# cached via the brew-shellenv _evalcache inline in config/sheldon/plugins.toml.
# The path=() block above already puts brew itself on PATH.
# `sheldon source` output is cached; regenerated when plugins.toml or the
# lock file changes, kept on failure. Delete the cache to force a rebuild.
if builtin command -v sheldon >/dev/null; then
  _sheldon_cache="${XDG_CACHE_HOME:-$HOME/.cache}/dotfiles/sheldon.zsh"
  _sheldon_toml="${XDG_CONFIG_HOME:-$HOME/.config}/sheldon/plugins.toml"
  _sheldon_lock="${XDG_DATA_HOME:-$HOME/.local/share}/sheldon/plugins.lock"
  if [[ ! -s "$_sheldon_cache" || "$_sheldon_toml" -nt "$_sheldon_cache" \
        || "$_sheldon_lock" -nt "$_sheldon_cache" ]]; then
    mkdir -p "${_sheldon_cache:h}"
    if sheldon source >| "$_sheldon_cache.new"; then
      mv -f "$_sheldon_cache.new" "$_sheldon_cache"
      # Wordcode, like the compdump and the _evalcache files: `source` picks up
      # <file>.zwc automatically while it is newer, so the generated plugin
      # loader is parsed once per regeneration instead of once per shell.
      zcompile "$_sheldon_cache"
    else
      rm -f "$_sheldon_cache.new"
    fi
  fi
  [[ -s "$_sheldon_cache" ]] && source "$_sheldon_cache"
  unset _sheldon_cache _sheldon_toml _sheldon_lock
fi

# CI strict mode: fail on actual command errors during .zshrc load.
# Enabled after plugins so an absent optional plugin doesn't abort the load.
if [[ -n "$CI" ]]; then
  setopt err_exit
  setopt err_return
fi

#=====================
# setopts
#=====================
setopt autocd # ディレクトリ名だけ打てば cd する
setopt autopushd # cd のたびに移動元を積む（cd -<Tab> で戻れる）
setopt nocorrectall # 引数のスペル訂正を聞いてこない
setopt histignoredups # 直前と同じコマンドは履歴に積まない
setopt histignorealldups # 同じコマンドを打つと古い方を履歴から消す
setopt pushdignoredups # 同じディレクトリを重ねて積まない
setopt interactivecomments # コマンドラインでも # 以降をコメントにする
setopt share_history # 他のシェルで打ったコマンドも履歴に出てくる
setopt incappendhistory # シェルの終了を待たず、実行のたびに履歴へ書く
setopt hist_fcntl_lock # fcntl histfile locking: cheaper than the default per-command lockfile dance
setopt multios # cmd >a >b で両方に書く（tee いらず）
setopt extended_history # 履歴に実行時刻を残す（bin/usage_report.sh が読む）
setopt noclobber # > で既存ファイルを上書きしない（>| で強制）
setopt listpacked # 補完候補を幅を詰めて並べる
setopt promptcr promptsp # 改行なしで終わった出力を消さず、プロンプトは次の行から出す
PROMPT_EOL_MARK='' # 既定の % を出さない。tmux の prefix + Y のコピーに混ざるため
setopt complete_in_word # カーソルが単語の途中でも補完する
setopt always_last_prompt # 補完候補を出してもプロンプトの位置を動かさない
setopt magic_equal_subst # --prefix=~/local の~も展開できるように
setopt ignore_eof # ⌃D でシェルを閉じない（exit で抜ける）
setopt auto_param_slash # ディレクトリを補完したら末尾に / を付ける
setopt mark_dirs # グロブで展開したディレクトリにも / を付ける
setopt list_types # 補完候補に種類の印（/ * @）を付ける
setopt auto_menu # Tab を続けて押すと候補を順に選ぶ
setopt auto_param_keys # 補完で付いた空白や / を、続けて打った ) などに合わせて消す
setopt print_eight_bit # 補完候補の日本語をエスケープせずに出す
setopt globdots # * や補完でドットファイルも対象にする

#=====================
# history & shell vars
#=====================
HISTFILE=~/.zsh_history
# Capped: an untrimmed histfile is parsed whole at every startup and gets
# slower forever (~1.5s at 2M entries vs ~50ms at 100k).
HISTSIZE=100000
SAVEHIST=100000
MAILCHECK=0
WORDCHARS='*?_-.[]~=&;!#$%^(){}<>'
watch=notme # watch and notify, other login user
zle_highlight+=(paste:none)

#=====================
# env
#=====================
export PAGER="less --RAW-CONTROL-CHARS --quit-if-one-screen --mouse -X"
export BAT_PAGER="less --RAW-CONTROL-CHARS --quit-if-one-screen -X"
export LESS='-M -i -f -Q'
(( $+commands[bat] )) && export MANPAGER="sh -c 'col -bx | bat -l man -p'"
# A coding agent's shell has no controlling terminal, so launching nvim here
# would hang a tool call indefinitely instead of erroring (e.g. `git commit`
# with no -m). $CLAUDECODE is set by Claude Code specifically; -t 0 alone
# would also misdetect a human's own non-interactive `zsh -c '...'`.
# The best editor that exists: a machine without nvim still gets one that
# opens, instead of `git commit` failing on a missing binary.
if [[ -t 0 && -z "$CLAUDECODE" ]]; then
  export EDITOR=vi
  for _e in vim nvim; do (( $+commands[$_e] )) && EDITOR=$_e; done
  unset _e
else
  export EDITOR=true
fi
export VISUAL="$EDITOR"
export GIT_EDITOR="$EDITOR"
export LANG=ja_JP.UTF-8
export CLICOLOR=1
export XDG_CONFIG_HOME="$HOME/.config"
export GPG_TTY=$TTY # zsh sets $TTY itself; saves a tty(1) fork per shell
# carapace: fall back to zsh's native completions for commands it has no spec for
export CARAPACE_BRIDGES='zsh,bash'

#=====================
# completion zstyles
#=====================
zstyle ':completion:*:default' menu select=1 # 補完候補の一覧をカーソルキーで選べる
zstyle ':completion:*' matcher-list 'm:{a-z}={A-Z}' # 小文字で打っても大文字の候補に当たる
# 候補が無ければ * などのパターンを展開し、それでも無ければ打ち間違いを直して出す
zstyle ':completion:*' completer _complete _match _approximate
zstyle ':completion:*' squeeze-slashes true # a//b を a/b とみなして補完する
zstyle ':completion:*:cd:*' ignore-parents parent pwd # cd ../<Tab> に今いるディレクトリを出さない
# パッケージ名など遅い補完の結果を貯めて、2回目から速く出す
zstyle ':completion:*' use-cache on
zstyle ':completion:*' cache-path ~/.zcompcache
# `-e` (evaluated on each lookup): LS_COLORS is exported by the vivid-ls-colors
# plugin, which config/sheldon/plugins.toml defers until after the first prompt,
# so a plain value would capture it empty. Nothing else here may read it eagerly.
zstyle -e ':completion:*' list-colors 'reply=( ${(s.:.)LS_COLORS} )'

#=====================
# aliases
#=====================
# --hyperlinkはeza側にauto相当の指定がなく常時有効になるため、パイプ/リダイレクト時に
# OSC8エスケープシーケンスがterminal/tmux側で正しく解釈されず表示が乱れることがある。
# TTY出力時のみ有効化する。
# Without eza (a machine that has only the basics) ls stays the system ls, and
# ll falls back to the same listing in plain ls flags.
ls() {
  if (( ! $+commands[eza] )); then
    if [[ $OSTYPE == linux* ]]; then command ls --color=auto "$@"; else command ls -G "$@"; fi
  elif [[ -t 1 ]]; then
    eza --hyperlink --icons auto "$@"
  else
    eza --icons auto "$@"
  fi
}
# A function, not an alias: this file compiles itself to wordcode (see the
# zcompile block at the bottom) and zsh maps that .zwc instead of parsing the
# source, so an alias here is resolved once - when the file is compiled - while
# a function body is resolved when it runs. `chpwd` and `l` below both list with
# `ll`, and as an alias it reached them as a bare unresolvable word in every
# shell but the first one on a machine (`command not found: ll` on every cd).
ll() {
  if (( $+commands[eza] )); then
    ls --long --all --git-repos-no-status --time-style=relative --sort=modified "$@"
  else
    ls -lAtr "$@"
  fi
}
# Names present before the aliases below are not this repo's: the own-name
# counts in the usage hook keep only aliases defined in this block.
_usage_aliases_before=(${(k)aliases})
alias mv='nocorrect mv'
alias cp='nocorrect cp -v' # verbose
alias mkdir='nocorrect mkdir'
(( $+commands[nvim] )) && alias vi='nvim'
alias reload="exec zsh"
# The interactive command line only: functions in this file call `builtin cd`
# instead, for the same reason `ll` above is a function - whether an alias
# reaches them depends on which of the two load paths ran. Nothing is lost:
# zoxide records the jump from its own chpwd hook, however the directory
# changed.
[[ $- == *i* ]] && (( $+commands[zoxide] )) && alias cd="z"
# Guarded because each shadows a command that works without the dotfiles: an
# unguarded alias does not replace `cat`, it takes it away.
(( $+commands[bat] ))    && alias cat='bat'
(( $+commands[bat] ))    && alias less='bat --pager=less'
(( $+commands[curlie] )) && alias curl='curlie' # for pretty-print
(( $+commands[btop] ))   && alias top='btop'
(( $+commands[gping] ))  && alias ping='gping'
(( $+commands[doggo] ))  && alias dig='doggo'
alias grep='grep --color=auto'
# egrep is obsolescent (grep >=3.8 warns): keep the muscle memory but route
# through the grep alias above, so it gets color and skips the warning.
alias egrep='grep -E'
typeset -ga _usage_own_aliases=(${(k)aliases:|_usage_aliases_before})
unset _usage_aliases_before

#=====================
# macOS parity shims
#=====================
# pbcopy / pbpaste / open ship with every mac, so they end up baked into muscle
# memory, snippets (see `snip` below) and scripts shared across both machines.
# Defined off macOS only — the $OSTYPE test is free, whereas asking whether
# `pbcopy` exists is a PATH miss, and a miss has to walk every entry of $PATH.
# Under WSL that means stat()ing the inherited Windows path (/mnt/c/Program
# Files/..., /mnt/c/Users/.../WindowsApps, ...) across the 9p mount: ~90ms per
# lookup, ~280ms of startup for these three alone.
#
# The provider inside each function is chosen when the function runs, not when
# the shell starts: a display can appear mid-session (WSLg, an ssh -X login),
# and nothing is probed until something is actually copied.
if [[ $OSTYPE != darwin* ]]; then
  pbcopy() {
    if [[ -n "$WAYLAND_DISPLAY" ]] && builtin command -v wl-copy >/dev/null; then
      wl-copy
    elif [[ -n "$DISPLAY" ]] && builtin command -v xclip >/dev/null; then
      xclip -selection clipboard -in
    elif builtin command -v clip.exe >/dev/null; then
      # WSL with no display at all: reach the Windows clipboard over /mnt/c
      # interop. clip.exe takes UTF-8 as-is on current Windows builds.
      clip.exe
    else
      print -u2 "pbcopy: no clipboard provider (wl-copy / xclip / clip.exe)"
      return 1
    fi
  }

  pbpaste() {
    if [[ -n "$WAYLAND_DISPLAY" ]] && builtin command -v wl-paste >/dev/null; then
      wl-paste --no-newline
    elif [[ -n "$DISPLAY" ]] && builtin command -v xclip >/dev/null; then
      xclip -selection clipboard -out
    elif builtin command -v powershell.exe >/dev/null; then
      # Get-Clipboard returns CRLF line endings and appends a newline of its
      # own. $(...) strips every trailing newline, `print -r --` puts back the
      # single one a pipeline expects; unlike macOS pbpaste this therefore
      # normalises the trailing whitespace of what was copied.
      local text
      text=$(powershell.exe -NoProfile -NonInteractive -Command Get-Clipboard 2>/dev/null | tr -d '\r')
      print -r -- "$text"
    else
      print -u2 "pbpaste: no clipboard provider (wl-paste / xclip / powershell.exe)"
      return 1
    fi
  }

  # `open FILE|URL|.` -> hand it to the desktop's default handler.
  open() {
    if builtin command -v wslview >/dev/null; then
      # WSL: wslview (from wslu) translates the path and lets Windows pick the
      # app, so `open .` lands in Explorer the way it lands in Finder.
      wslview "$@"
    elif builtin command -v xdg-open >/dev/null; then
      xdg-open "$@"
    else
      print -u2 "open: no handler (wslview / xdg-open)"
      return 1
    fi
  }
fi

#=====================
# keybindings
#=====================
# NOTE: keybindings in this file (also ^G / ^X^N defined near their widgets)
# are documented in KEYBINDINGS.md (repo root) — update it when they change.
bindkey "^\\" undo

#=====================
# utility functions
#=====================
# Absolute repo root (resolves the ~/.zshrc symlink); used by helpers that
# read files shipped in the repo (e.g. `keys` -> KEYBINDINGS.md).
DOTFILES_ROOT="${${(%):-%x}:A:h}"

# Nothing else creates ~/tmp, so a new machine would otherwise fail here.
temp(){
  local dir
  mkdir -p "$HOME/tmp" &&
    dir="$(mktemp -d "$HOME/tmp/$(date +'%Y%m%d').$1${1:+.}XXXXXX")" &&
    builtin cd "$dir"
}

# Jump to a cloned repo; tmux's prefix + G picks from the same list.
g() {
  local dir
  dir=$("$DOTFILES_ROOT/bin/ghq_pick.sh" "$*") && builtin cd "$dir"
}

# git worktree jump via fzf (in the style of g): cd into a chosen worktree.
w() {
  local row
  # Separate the path from the labels with a tab so spaces survive selection.
  row=$(git worktree list --porcelain | awk '
    /^worktree / { printf "%s\t", substr($0, 10) }
    /^HEAD /     { printf "%.7s ", $2 }
    /^branch /   { sub("^branch refs/heads/", ""); printf "[%s]", $0 }
    /^detached$/ { printf "(detached HEAD)" }
    /^bare$/     { printf "(bare)" }
    /^(locked|prunable)/ { printf " %s", $1 }
    /^$/         { print "" }
  ' | fzf --preview '' --query="$*") || return 0
  test -z "$row" || builtin cd "${row%%$'\t'*}"
}

# The counterpart to w: cut a *new* worktree for a branch and land in it, so a
# second line of work can start without disturbing whatever the main checkout
# is holding. bin/worktree_new.sh decides the base (origin's default branch,
# freshly fetched) and prints the path; this only moves there.
W() {
  local dir
  dir=$(worktree_new.sh "$@") || return
  builtin cd "$dir"
}

c() {
  kubectx
}

# Command snippets for the ^X^N picker: `snip add [note]` registers the
# previous command (optionally annotated), `snip` opens the file in $EDITOR.
snip() {
  local file="${XDG_CONFIG_HOME:-$HOME/.config}/zsh/snippets"
  if [[ "$1" == "add" ]]; then
    shift
    local last
    last=$(fc -ln -1 | sed 's/^[[:space:]]*//')
    [[ -n "$last" ]] || { echo "snip: no previous command" >&2; return 1 }
    [[ -n "$*" ]] && last+=" # $*"
    print -r -- "$last" >> "$file"
    echo "snip: added: $last"
  else
    "${EDITOR:-vi}" "$file"
  fi
}

# KEYBINDINGS.md lookup: fzf across every layer's binding/helper tables,
# each row prefixed with its section heading. Answers "what was that key?"
# without leaving the prompt. The picker itself lives in bin/keys.sh so that
# tmux's `prefix + ?` popup and the ⌃+X ? widget below all show one list.
keys() {
  "$DOTFILES_ROOT/bin/keys.sh" "$@"
}

# Encrypts a file or folder into PATH.tar.age and, unless --public-only,
# checks it opens before saying so; `seal --remove` then drops the original.
# See bin/seal.sh.
seal() {
  "$DOTFILES_ROOT/bin/seal.sh" "$@"
}

# Lists what this Mac lacks compared with the repo and offers y/n fixes.
# Short on purpose: on a managed Mac it is typed by hand. See bin/mac_doctor.sh.
mac-doctor() {
  "$DOTFILES_ROOT/bin/mac_doctor.sh" "$@"
}

# Prints a secret from Bitwarden, through a Keychain copy so a new shell
# never asks for the master password. See bin/secret.sh.
secret() {
  "$DOTFILES_ROOT/bin/secret.sh" "$@"
}

#=====================
# zle widgets
#=====================
# fzf snippet picker -> insert into the command line. Snippets live in
# $XDG_CONFIG_HOME/zsh/snippets (one per line; register with `snip add`).
# The current LBUFFER seeds the query and the selection replaces it.
search_snippet_and_replace_lbuffer() {
  local snippets="${XDG_CONFIG_HOME:-$HOME/.config}/zsh/snippets"
  local snippet
  snippet=$(grep -vE '^[[:space:]]*(#|$)' "$snippets" 2>/dev/null | fzf --query="$LBUFFER")
  [[ -n "$snippet" ]] && LBUFFER="$snippet"
  zle redisplay
}
zle -N search_snippet_and_replace_lbuffer
bindkey '^X^N' search_snippet_and_replace_lbuffer

# which-key style cheatsheet on ⌃+X ?: the same picker as `keys` and as tmux's
# `prefix + ?`, but reachable from a zle widget, i.e. mid-command without
# throwing away what is already typed. fzf runs in --height mode so it draws
# *below* the prompt rather than clearing the screen, and nothing is inserted
# when it closes — this is a lookup, not a completion, so the selection is
# discarded and the line under edit is redrawn untouched.
# ⌃+X ? displaces compinit's _complete_debug (a completion-debugging widget
# this setup never uses); the rest of the ⌃+X table is left alone.
keys_widget() {
  "$DOTFILES_ROOT/bin/keys.sh" >/dev/null
  zle reset-prompt
}
zle -N keys_widget
bindkey '^X?' keys_widget

# ripgrep -> fzf -> nvim live grep [QUERY]
RELOAD='reload:rg --column --color=always --smart-case {q} || :'
OPENER='if [[ $FZF_SELECT_COUNT -eq 0 ]]; then
          nvim {1} +{2}     # No selection. Open the current line in Vim.
        else
          nvim +cw -q {+f}  # Build quickfix list for the selected items.
        fi'

livegrep () (
  fzf --disabled --ansi --multi \
      --bind "start:$RELOAD" --bind "change:$RELOAD" \
      --bind "enter:become:$OPENER" \
      --delimiter : \
      --preview 'bat --style=plain --color=always --highlight-line {2} {1}' \
      --preview-window '~4,+{2}+4/3,<80(up)' \
      --query "$*"
)
zle -N livegrep
bindkey '^G' livegrep

#=====================
# fzf
#=====================
export FZF_DEFAULT_COMMAND='rg --files --hidden --color=auto --follow --glob "!**/.git/*"'
export FZF_DEFAULT_OPTS=" \
  --height 20% --layout=reverse \
  --margin=0 --padding=0 --info=inline \
  --tiebreak=index --filepath-word \
  --exit-0 \
  --bind='ctrl-w:backward-kill-word,ctrl-k:kill-line' \
  --bind='ctrl-x:jump' \
  --bind='up:preview-page-up' \
  --bind='down:preview-page-down' \
  --bind=\"ctrl-o:execute:$OPENER\" \
  --bind='ctrl-z:ignore' \
  --bind='ctrl-]:replace-query' \
  --bind='?:toggle-preview' \
  --bind='alt-a:select-all,alt-d:deselect-all' \
"
export FZF_CTRL_T_COMMAND="$FZF_DEFAULT_COMMAND"
export FZF_CTRL_T_OPTS="$FZF_DEFAULT_OPTS --preview '$DOTFILES_ROOT/bin/fzf_preview.sh {}'"
# Ctrl-R history search: the one-line list truncates long/multi-line commands,
# so show the full selected entry in a wrapped preview and give the widget more
# height than the default 20% (appended after DEFAULT_OPTS, so --height wins here
# only). {} is the whole history line; `printf %s` renders it verbatim (no glob).
export FZF_CTRL_R_OPTS="$FZF_DEFAULT_OPTS \
  --height 40% \
  --preview 'printf %s {}' \
  --preview-window 'down:3:wrap' \
  --color 'header:italic' \
  --header 'fuzzy history search'"
export FZF_COMPLETION_OPTS="--border --info=inline"
# Use fd (https://github.com/sharkdp/fd) for listing path candidates.
# - The first argument to the function ($1) is the base path to start traversal
# - See the source code (completion.{bash,zsh}) for the details.
_fzf_compgen_path() {
  fd --hidden --follow --exclude ".git" . "$1"
}
# Use fd to generate the list for directory completion
_fzf_compgen_dir() {
  fd --type d --hidden --follow --exclude ".git" . "$1"
}

#=====================
# hooks
#=====================
autoload -Uz add-zsh-hook

# List the directory after every cd.
chpwd() {
  [[ -o interactive ]] || return
  ll
}

# Keep the tmux window name in sync with the current directory. Renames only
# when the name actually changed, so the common case (precmd on every prompt)
# forks nothing; the trade-off is that an external rename sticks until the
# next cd.
update_tmux_window () {
  [[ -n "$TMUX" ]] || return
  # '.' and ':' are target separators that tmux (>= 3.7) rejects in window
  # names ("invalid window name"), so map them to '_'.
  local name="${${PWD:t}//[.:]/_}"
  [[ "$name" == "${_tmux_window_name:-}" ]] && return
  # Cache only after a successful rename, so a transient failure (tmux briefly
  # off PATH mid-hook, server hiccup) is retried at the next prompt instead of
  # silently sticking the wrong name forever.
  tmux rename-window "$name" && _tmux_window_name="$name"
}
add-zsh-hook chpwd update_tmux_window
add-zsh-hook precmd update_tmux_window

# Emit OSC 133;A so tmux can track prompt positions (next-prompt/previous-prompt in copy mode).
# Prepend to PROMPT (after Starship sets it) so the mark lands at the exact moment zsh draws
# the prompt, avoiding cursor-position races with Starship's own terminal sequences.
# $PROMPT persists across precmd calls (Starship sets it once to a string containing a
# `$(...)` substitution zsh re-evaluates at render time), so the prepend must be guarded —
# otherwise every prompt in a long-lived tmux session stacks another marker onto it forever.
_tmux_prompt_mark() {
  [[ -n "$TMUX" ]] || return
  [[ "$PROMPT" == $'%{\e]133;A\a%}'* ]] && return
  PROMPT=$'%{\e]133;A\a%}'"$PROMPT"
}
add-zsh-hook precmd _tmux_prompt_mark

# Mark where a command's output starts and ends (OSC 133;C and D), so tmux's
# prefix + Y can copy the last output and #{pane_command_status} is filled in.
# D only after a C: an empty Enter runs no command and must not end one.
_tmux_output_open=
_tmux_output_start() {
  [[ -n "$TMUX" ]] || return 0
  _tmux_output_open=1
  print -n '\e]133;C\a'
}
_tmux_output_end() {
  local exit_status=$?
  [[ -n "$_tmux_output_open" ]] || return 0
  _tmux_output_open=
  print -n "\e]133;D;$exit_status\a"
}
add-zsh-hook preexec _tmux_output_start
add-zsh-hook precmd _tmux_output_end

# Feature hints: a tmux key gets forgotten unless it is named when it would
# have helped. Inside tmux, a command below leaves a one-line reminder of its
# key at the next prompt, once per key per shell. The text is the binding's own
# -N note from .tmux.conf, so a rebind changes the hint with it. Printed from
# precmd, not preexec: a pager (git diff, git log) would bury it.
typeset -gA _feature_hint_shown
_feature_hint_key=
_feature_hint_match() {
  [[ -n "$TMUX" ]] || return 0
  case "$1" in
    'git diff'*) _feature_hint_key=v ;;
    'git log'*) _feature_hint_key=V ;;
    'tmux a'*|'tmux ls'*) _feature_hint_key=f ;;
  esac
  return 0
}
_feature_hint() {
  local key=$_feature_hint_key
  _feature_hint_key=
  [[ -n "$key" && -z "${_feature_hint_shown[$key]}" ]] || return 0
  _feature_hint_shown[$key]=1
  # list-keys prints "[C-t] v note": drop words up to the key itself, as tmux
  # versions differ on whether the prefix comes first.
  local -a note=(${=$(tmux list-keys -N -T prefix -- "$key" 2>/dev/null)})
  note=("${(@)note[${note[(i)$key]}+1,-1]}")
  (( $#note )) && print -r -- $'\e[2m'"hint: prefix + $key → ${note[*]}"$'\e[0m'
  return 0
}
add-zsh-hook preexec _feature_hint_match
add-zsh-hook precmd _feature_hint

# Ring the bell when a command over 30s ends in a pane nobody is looking at, so
# tmux marks its window (Ghostty's own notice needs OSC 133, which tmux eats).
# Watched means a client shows this pane and its terminal has focus
# (focus-events in .tmux.conf); a terminal that never reports focus stays
# focused from attach, so there it falls back to "shown".
_long_command_started=
_long_command_mark() { _long_command_started=$SECONDS }
_long_command_bell() {
  local started=$_long_command_started
  _long_command_started=
  [[ -n "$TMUX" && -n "$started" ]] || return 0
  # Anything but whole seconds (`30s`) would print `bad math expression` above
  # every prompt and never ring, so it gets the default instead.
  local limit=${LONG_COMMAND_BELL_SECONDS:-30}
  [[ $limit == <-> ]] || limit=30
  (( SECONDS - started >= limit )) || return 0
  local -a viewers
  viewers=(${(f)"$(tmux list-clients -F '#{m:*focused*,#{client_flags}} #{pane_id}' 2>/dev/null)"})
  (( ${viewers[(Ie)1 $TMUX_PANE]} )) || print -n '\a'
  return 0
}
add-zsh-hook preexec _long_command_mark
add-zsh-hook precmd _long_command_bell

# Usage log: which commands get typed, and how often, so tools can be judged by
# use (bin/usage_counts.sh reads it). Kept is the name in each command position
# and, for the tools below whose first argument is a subcommand, the first
# listed subcommand and the names of the options — never a value, a path or a
# time of day. One command per line, in a file per local day, on this machine only.
# The directory is 0700: every command typed passes through it. Off unless
# DOTFILES_USAGE_LOG=1 (in ~/.zshrc.local): a machine that has not been asked
# keeps nothing. DOTFILES_NO_USAGE_LOG=1 wins over it, for test shells.
#
# Own-name counts, on everywhere: how often each alias and function this repo
# defines, and each of its bin/ scripts, is typed, so a weekly look can tell
# which helpers earn their place (bin/usage_tsv_report.sh zsh). Only those
# names, nothing else typed. They gather in memory and reach
# $XDG_STATE_HOME/zsh-usage/usage.tsv as "<day>\t<name>\t<count>" lines in
# batches (see _usage_own_flush), so a command costs no write and no fork.
zmodload -F zsh/datetime +b:strftime +p:EPOCHSECONDS +p:EPOCHREALTIME
_usage_log_dir=${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/usage
# Only tools whose first argument is always a subcommand, and only the
# subcommands listed: any other word (a git alias, a pasted secret) is not
# kept. Add a subcommand here to have it counted.
typeset -gA _usage_log_subcommands=(
  brew 'bundle cleanup doctor info install list outdated search services tap uninstall update upgrade'
  cargo 'add build check clippy fmt install run test update'
  docker 'build compose exec images inspect logs ps pull push rm rmi run start stop system volume'
  gh 'api auth browse issue pr release repo run search secret workflow'
  git 'add bisect blame branch checkout cherry-pick clean clone commit config diff fetch grep init log merge mv
    pull push rebase reflog remote reset restore revert rm show stash status switch tag worktree'
  go 'build get install mod run test vet'
  kubectl 'apply config delete describe edit exec get logs port-forward rollout scale'
  launchctl 'bootout bootstrap kickstart list load print unload'
  mise 'exec install ls outdated run upgrade use'
  npm 'ci exec install run test update'
  pnpm 'add exec install run test update'
  systemctl 'daemon-reload disable enable restart start status stop'
  tmux 'attach kill-server kill-session ls new new-session source-file'
  uv 'add lock pip run sync tool venv'
)
typeset -gA _usage_own_counts _usage_own_known
typeset -g _usage_own_day= _usage_own_pending=0 _usage_own_since=0
# Uses held in memory before they are written, and how long the oldest may
# wait: few enough that a shell killed without running zshexit loses little.
_usage_own_batch=20 _usage_own_wait=600
_usage_own_flush() {
  (( $#_usage_own_counts )) || return 0
  local dir=${XDG_STATE_HOME:-$HOME/.local/state}/zsh-usage name
  local -a lines
  for name in ${(ok)_usage_own_counts}; do
    lines+=("$_usage_own_day"$'\t'"$name"$'\t'"$_usage_own_counts[$name]")
  done
  _usage_own_counts=() _usage_own_pending=0
  [[ -d $dir ]] || mkdir -p -- "$dir" 2>/dev/null || return 0
  print -rl -- $lines >>| "$dir/usage.tsv" 2>/dev/null
  return 0
}
# Whether a command word that is not a path names one of this repo's own
# helpers, in the order zsh resolves it: alias, function, builtin, command.
_usage_is_own() {
  if (( $+aliases[$1] )); then
    (( ${_usage_own_aliases[(Ie)$1]} ))
  elif (( $+functions[$1] )); then
    # A function typed at the prompt has the relative source `zsh`.
    [[ ${functions_source[$1]} == /* && ${functions_source[$1]:A} == $DOTFILES_ROOT/* ]]
  elif (( $+builtins[$1] )); then
    return 1
  else
    [[ -n ${commands[$1]} && ${commands[$1]:A:h} == $DOTFILES_ROOT/bin ]]
  fi
}
_usage_log_record() {
  [[ -z "${DOTFILES_NO_USAGE_LOG:-}" ]] || return 0
  # First line only: preexec gets a heredoc's body too, and a pasted secret
  # often travels in one.
  local -a words names own
  words=(${(z)${1%%$'\n'*}})
  # at_command: the next word is the command. skip_next: the next word is the
  # file of a redirection. detail: set after a subcommand tool, whose entry is
  # rebuilt from tool, sub (its listed subcommand) and opts (option names).
  local word at_command=1 skip_next=0 detail=0 tool sub opts dir
  for word in $words; do
    case $word in
      # `)` and `;;` end a case pattern and a case branch.
      ('|'|'||'|'&&'|';'|'|&'|'&'|'&|'|'&!'|')'|';;'|';&'|';|') at_command=1 skip_next=0 detail=0; continue ;;
    esac
    if (( skip_next )); then
      skip_next=0
      continue
    fi
    # A redirection operator, with an fd before it; not `<(...)`, and not a
    # quoted word that holds a `>`, since (z) keeps the quotes.
    local op=${${word#[0-9]}#'&'}
    if [[ $op == ['<>']* && $op != ['<>']'('* ]]; then
      skip_next=1
      continue
    fi
    if (( ! at_command )); then
      (( detail )) || continue
      case $word in
        # After `--` every word is an argument, whatever it looks like.
        (--) detail=0; continue ;;
        # A long option up to `=`, lowercase and hyphens only, as option names
        # are and secrets rarely are; a short one by its first letter alone, as
        # `-pVALUE` glues a value on.
        (--*) word=${word%%=*}
              [[ $word == --[a-z]* && $word != *[^a-z-]* && ${#word} -le 32 ]] && opts+=" $word" ;;
        (-*) [[ ${word[2]} == [A-Za-z] ]] && opts+=" -${word[2]}" ;;
        # Only a listed subcommand is kept, so a directory (`git -C <dir>`),
        # an option value or a pasted secret is passed over.
        (*) [[ -z $sub ]] && (( ${${=_usage_log_subcommands[$tool]}[(Ie)$word]} )) && sub=$word ;;
      esac
      names[-1]="$tool${sub:+ $sub}$opts"
      continue
    fi
    case $word in
      # Words that put a command next.
      ('('|'{'|'!'|do|then|else|elif|if|while|until|time|coproc|nocorrect|noglob|-*|*=*) continue ;;
      (sudo|command|builtin|exec|nohup) continue ;;
      # Words followed by a list, a pattern or a test, not by a command.
      (for|foreach|select|case|repeat|'[['|'((') at_command=0; continue ;;
    esac
    at_command=0
    # Only a word zsh would run is logged. A password typed at the prompt by
    # mistake, or a typo, is not a command, so it never reaches the file, and
    # neither does anything after it.
    [[ $word == '~/'* ]] && word=$HOME/${word#'~/'}
    dir=
    if [[ $word == */* ]]; then
      [[ -f $word && -x $word ]] || continue
      dir=${word:A:h}
      word=${word:t}
    elif ! (( $+commands[$word] || $+aliases[$word] || $+functions[$word] || $+builtins[$word] )); then
      continue
    fi
    [[ $word != *[^A-Za-z0-9_.+:@-]* && ${#word} -le 64 ]] || continue
    names+=($word)
    if [[ -n $dir ]]; then
      [[ $dir == $DOTFILES_ROOT/bin ]] && own+=($word)
    else
      if (( ! $+_usage_own_known[$word] )); then
        if _usage_is_own $word; then _usage_own_known[$word]=1; else _usage_own_known[$word]=0; fi
      fi
      (( _usage_own_known[$word] )) && own+=($word)
    fi
    # An alias or function of the same name may take anything first.
    if (( $+_usage_log_subcommands[$word] && ! $+aliases[$word] && ! $+functions[$word] )); then
      detail=1 tool=$word sub= opts=
    fi
  done
  (( $#names )) || return 0
  local day
  strftime -s day %Y-%m-%d $EPOCHSECONDS
  if (( $#own )); then
    # A batch holds one day's uses: the day goes on every line it writes.
    [[ $day == $_usage_own_day ]] || _usage_own_flush
    (( _usage_own_pending )) || _usage_own_since=$EPOCHSECONDS
    _usage_own_day=$day
    for word in $own; do
      _usage_own_counts[$word]=$(( ${_usage_own_counts[$word]:-0} + 1 ))
    done
    (( (_usage_own_pending += $#own) >= _usage_own_batch || EPOCHSECONDS - _usage_own_since >= _usage_own_wait )) &&
      _usage_own_flush
  fi
  [[ "${DOTFILES_USAGE_LOG:-}" == 1 ]] || return 0
  [[ -d $_usage_log_dir ]] || mkdir -m 700 -p -- "$_usage_log_dir" 2>/dev/null || return 0
  print -rl -- $names >>| "$_usage_log_dir/$day.log" 2>/dev/null
  local first
  for first in ${names%% *}; do
    (( $+_usage_wait_skip[$first] )) && return 0
  done
  _usage_wait_line=${(j: | :)names} _usage_wait_day=$day _usage_wait_start=$EPOCHREALTIME
  return 0
}
# Wait log: how long each logged command kept the prompt away, so the commands
# that make a person wait most (uses × seconds) can be found and sped up
# (bin/usage_counts.sh --wait). Same switch, same names, same directory as the
# usage log; "<seconds>\t<commands>" lines in <day>.wait, only for a wait that
# rounds to a second or more, so a quick command costs nothing but two assignments.
# Tools that wait on the person rather than the other way round are not timed:
# editors, pagers, remote and nested shells, REPLs and agents.
typeset -gA _usage_wait_skip
for _w in vi vim nvim nano emacs less more man bat ssh mosh tmux screen zsh bash sh \
    python python3 node irb ghci psql sqlite3 mysql top htop btop watch fzf lazygit tig \
    claude codex gemini; do
  _usage_wait_skip[$_w]=1
done
unset _w
typeset -g _usage_wait_line= _usage_wait_day= _usage_wait_start=
_usage_wait_record() {
  [[ -n $_usage_wait_start ]] || return 0
  # Rounded to whole seconds: an integer assignment truncates, so add a half.
  local -i waited=$(( EPOCHREALTIME - _usage_wait_start + 0.5 ))
  local line=$_usage_wait_line day=$_usage_wait_day
  _usage_wait_start=
  (( waited >= 1 )) || return 0
  print -r -- "$waited"$'\t'"$line" >>| "$_usage_log_dir/$day.wait" 2>/dev/null
  return 0
}
add-zsh-hook preexec _usage_log_record
add-zsh-hook precmd _usage_wait_record
add-zsh-hook zshexit _usage_own_flush

# Ship a dotfiles PR: push → create PR → auto-merge → wait for MERGED → switch to main.
# Stays on the branch until the PR actually merges, so symlinked dotfiles never revert mid-flight.
dotfiles-ship() {
  local branch
  branch=$(git rev-parse --abbrev-ref HEAD) || return 1
  git push -u origin HEAD || return 1
  gh pr create --fill || return 1
  gh pr merge --auto --merge || return 1
  echo "Waiting for CI..."
  gh pr checks --watch
  echo "Waiting for merge..."
  until [[ $(gh pr view --json state -q '.state') == "MERGED" ]]; do
    sleep 3
  done
  git switch main
  git pull
  git branch -d "$branch"
}

#=====================
# load other settings
#=====================
source-if-exist() {
  file_path="$1"
  if [[ -f "$file_path" ]]; then
    source "$file_path"
    return $?
  fi
  return 0
}

# host-based config
source-if-exist "$XDG_CONFIG_HOME/hosts/${${HOST%%.*}:l}.zshrc"

# local config
source-if-exist "$HOME/.zshrc.local"

#=====================
# dotfiles sync reminder
#=====================
# Remind at startup when the dotfiles repo needs syncing between machines
# (uncommitted / unpushed / behind upstream) so updates aren't forgotten when
# hopping between home and office. Notify-only: prints the cached result and
# refreshes it in a background job, so startup never blocks on git (the
# warning can be one shell stale). Skipped in CI via DOTFILES_NO_SYNC_CHECK.
if [[ -z "${DOTFILES_NO_SYNC_CHECK:-}" ]]; then
  _dotfiles_dir="${${(%):-%x}:A:h}"
  [[ -x "$_dotfiles_dir/bin/dotfiles_sync_check.sh" ]] && "$_dotfiles_dir/bin/dotfiles_sync_check.sh"
  unset _dotfiles_dir
fi

#=====================
# Brewfile drift reminder
#=====================
# Remind at startup when a Brewfile bundle has packages that aren't installed
# yet (after adding a formula, or on a freshly bootstrapped machine). Notify
# only: prints the cached result and refreshes it in a background job (at most
# once per 24h), so startup never blocks on brew; see bin/brew_bundle_check.sh.
# Skipped in CI via DOTFILES_NO_BREW_CHECK.
if [[ -z "${DOTFILES_NO_BREW_CHECK:-}" ]]; then
  _dotfiles_dir="${${(%):-%x}:A:h}"
  [[ -x "$_dotfiles_dir/bin/brew_bundle_check.sh" ]] && "$_dotfiles_dir/bin/brew_bundle_check.sh"
  unset _dotfiles_dir
fi

#=====================
# mise missing-tool reminder
#=====================
# A tool in mise's config that is not installed is re-resolved on every precmd,
# so it taxes each prompt and says nothing; a mise other than the release CI
# pins writes mise.lock entries CI rejects. Notify-only: prints the cached
# result and refreshes it in a background job, so startup never waits on mise.
# Skipped in CI via DOTFILES_NO_MISE_CHECK.
if [[ -z "${DOTFILES_NO_MISE_CHECK:-}" ]]; then
  _dotfiles_dir="${${(%):-%x}:A:h}"
  [[ -x "$_dotfiles_dir/bin/mise_missing_check.sh" ]] && "$_dotfiles_dir/bin/mise_missing_check.sh"
  unset _dotfiles_dir
fi

#=====================
# wordcode cache for this file
#=====================
# zsh maps <startup-file>.zwc instead of parsing the file itself whenever the
# .zwc is newer, so compiling this file once takes its parse off every later
# startup: 18.7ms -> 17.6ms best-of-40, reproduced across three interleaved A/B
# rounds on zsh 5.9 (this file is 21KB). Same trick already used for
# .zcompdump, the _evalcache files and sheldon's cache above.
#
# Cheap to keep honest: `zcompile ~/.zshrc` writes ~/.zshrc.zwc next to the
# *symlink*, never into the repo, and zsh falls straight back to the source the
# moment the source is newer - so a `git pull` invalidates it on its own and
# this block just rebuilds it in the next shell.
#
# Compiled *with* alias expansion (no -U): zcompile resolves aliases as they
# stand when it runs - at the bottom of this file, with every alias above
# already defined - while parsing the source resolves each line against only the
# aliases defined above it. Neither order is the other, so the two load paths
# agree only as long as nothing here depends on an alias defined here: functions
# list with the `ll` function and jump with `builtin cd`, never the aliases. The
# only uses left ahead of the alias block are `mkdir`/`mv` in the sheldon cache
# code above, whose aliases are bare `nocorrect` wrappers that change nothing
# when they are baked in.
#
# Compiled under a temp name and renamed: zcompile writes in place, so a shell
# killed mid-write would leave a truncated .zwc, which zsh then reports as
# "invalid zwc file" on stderr at *every* startup until something regenerates
# it. The rename makes the swap atomic, so a reader sees either the old file or
# the new one.
() {
  local src="${ZDOTDIR:-$HOME}/.zshrc"
  if [[ -f "$src" && ! "$src.zwc" -nt "$src" ]]; then
    if zcompile "$src.new.zwc" "$src" 2>/dev/null; then
      mv -f "$src.new.zwc" "$src.zwc" 2>/dev/null || rm -f "$src.new.zwc" 2>/dev/null
    fi
  fi
  return 0
}
