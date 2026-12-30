#!/bin/bash

# Pins these KEYBINDINGS.md tables against the configs that bind their
# keys: Terminal (config/ghostty/config's `keybind = ` lines), AeroSpace and
# Service mode (.aerospace.toml's `key = command` bindings), tmux's With
# prefix and Copy mode (.tmux.conf), tmux's no-prefix tables (.tmux.conf's -n
# binds, through the keys Ghostty sends), Text editing (hammerspoon/init.lua's
# remaps, in one direction: the rest of that table is macOS built-in),
# zsh's keys (.zshrc's `bindkey` lines) and Abbreviations
# (config/zsh/abbr.zsh's ABBR_MAP), and Neovim's Space (leader), window
# (Ctrl+h/j/k/l), LSP go-to (gd/gy/gi) and debug (F5/F9/F10/F11/Shift+F11)
# keys (config/nvim/lua's `vim.keymap.set` and local `map` calls). A
# renamed or removed keybind fails here instead of leaving the reference
# quietly wrong — the failure mode claudecode/rules/tooling.md names: a rule
# held up by remembering.
#
# Not covered yet: Neovim's remaining non-leader keys (Tab, Esc, jumplist
# Ctrl+o/i, Ctrl+Space, yank-ring and insert-mode completion), whose cells mix
# plugin defaults and builtins with maps; and the tables no config here binds.

set -euo pipefail

BASE_DIR=$(cd "$(dirname "$(readlink -f "$0")")/.." || exit 1; pwd)
cd "$BASE_DIR" || exit 1

# Overridable so the bats tests can point at fixtures instead of the repo's
# own files.
GHOSTTY_CONFIG="${CHECK_KEYBINDINGS_GHOSTTY_CONFIG:-config/ghostty/config}"
AEROSPACE_CONFIG="${CHECK_KEYBINDINGS_AEROSPACE_CONFIG:-.aerospace.toml}"
HAMMERSPOON_CONFIG="${CHECK_KEYBINDINGS_HAMMERSPOON_CONFIG:-hammerspoon/init.lua}"
TMUX_CONFIG="${CHECK_KEYBINDINGS_TMUX_CONFIG:-.tmux.conf}"
ZSHRC="${CHECK_KEYBINDINGS_ZSHRC:-.zshrc}"
ABBR_CONFIG="${CHECK_KEYBINDINGS_ABBR_CONFIG:-config/zsh/abbr.zsh}"
NVIM_DIR="${CHECK_KEYBINDINGS_NVIM_DIR:-config/nvim/lua}"
DOC="${CHECK_KEYBINDINGS_DOC:-KEYBINDINGS.md}"

# Ghostty keybinds with no row of their own in the Terminal table: they are
# the "⌥+0~5 go to AeroSpace" footnote below it, not a row in it.
ALLOWED_UNDOCUMENTED=("alt+0" "alt+1" "alt+2" "alt+3" "alt+4" "alt+5")

# Rows of the tmux "With prefix" table whose key .tmux.conf never binds,
# each bound somewhere this script does not parse.
TMUX_PREFIX_BOUND_ELSEWHERE=(
  "m"     # tmux's own default: mark pane
  "Tab"   # tmux 3.8's own default: window picker
  "g"     # tmux 3.8's own default: floating pane placement
  "*"     # tmux 3.7's own default: new floating pane
  "f"     # config/tmux-agent-status/agent-status.tmux, its own default key
  "F"     # tmux-fzf's default key
  "Enter" # tmux-menus' second default trigger
  "C-s"   # tmux-resurrect's default save key
  "C-r"   # tmux-resurrect's default restore key
)

# Rows of the zsh table whose key .zshrc never binds with its own `bindkey`.
ZSH_BOUND_ELSEWHERE=(
  "ctrl+r" # fzf's key-bindings.zsh (sheldon plugin): history search
  "ctrl+t" # fzf's key-bindings.zsh (sheldon plugin): file picker
  # zsh's own emacs keymap, which `bindkey -e` selects.
  "ctrl+a" "ctrl+e" "ctrl+w" "ctrl+u" "ctrl+l" "alt+b" "alt+f" "alt+d"
)

# Space rows of the Neovim tables that no `vim.keymap.set` here binds.
NVIM_LEADER_BOUND_ELSEWHERE=(
  "Space+j" # any-jump.vim's own default mapping
)

NVIM_LUA_FILES=()

# canon_to <key spec>: REPLY is the spec in canonical form. In REPLY and not
# printed, because reading it back with "$(...)" would start a process per key.
# A spec (a Ghostty trigger like "super+shift+o", or a KEYBINDINGS.md token
# already split down to one modifier+base combo) becomes a lowercase
# "ctrl+alt+shift+cmd+<base>" string, omitting absent modifiers, so both sides
# compare equal regardless of which words, symbols, or modifier order they
# started from.
canon_to() {
  local raw="${1#global:}"
  local have_ctrl=0 have_alt=0 have_shift=0 have_cmd=0
  local base="" part parts
  local IFS='+'
  read -ra parts <<<"$raw"
  # Guarded because bash 3.2 under `set -u` exits on an empty "${parts[@]}",
  # which an empty key name produces.
  for part in ${parts[@]+"${parts[@]}"}; do
    if [[ "$part" == *[[:upper:]]* ]]; then
      lowercase_to "$part"
      part="$REPLY"
    fi
    case "$part" in
      super | cmd | '⌘') have_cmd=1 ;;
      alt | option | '⌥') have_alt=1 ;;
      ctrl | control | '⌃') have_ctrl=1 ;;
      shift | '⇧') have_shift=1 ;;
      digit_*) base="${part#digit_}" ;;
      arrow_left | '←') base="left" ;;
      arrow_right | '→') base="right" ;;
      arrow_up | '↑') base="up" ;;
      arrow_down | '↓') base="down" ;;
      # Ghostty's physical key names, shown in the doc by their US symbol.
      bracket_left) base="[" ;;
      bracket_right) base="]" ;;
      quote) base="'" ;;
      backslash) base="\\" ;;
      semicolon) base=";" ;;
      minus) base="-" ;;
      *) base="$part" ;;
    esac
  done
  # Fixed order (not alphabetical, just consistent) so both sides of the
  # comparison always build the same string regardless of which order the
  # source listed its modifiers in.
  [ "$have_ctrl" -eq 1 ] && base="ctrl+${base}"
  [ "$have_alt" -eq 1 ] && base="alt+${base}"
  [ "$have_shift" -eq 1 ] && base="shift+${base}"
  [ "$have_cmd" -eq 1 ] && base="cmd+${base}"
  REPLY="$base"
}

# lowercase_to <text>: REPLY is the text with A-Z lowered. macOS's bash 3.2 has
# no ${text,,}.
lowercase_to() {
  local upper=ABCDEFGHIJKLMNOPQRSTUVWXYZ lower=abcdefghijklmnopqrstuvwxyz i
  REPLY="$1"
  for ((i = 0; i < 26; i++)); do
    REPLY=${REPLY//"${upper:i:1}"/${lower:i:1}}
  done
}

# canon_to, printed.
canon() {
  canon_to "$1"
  printf '%s\n' "$REPLY"
}

# The Ghostty keybinds actually configured, one canonical key per line.
configured_keys() {
  local trig c allowed skip
  grep -E '^keybind = ' "$GHOSTTY_CONFIG" |
    sed -E 's/^keybind = //; s/=.*//' |
    while IFS= read -r trig; do
      canon_to "$trig"
      c="$REPLY"
      skip=0
      for allowed in "${ALLOWED_UNDOCUMENTED[@]}"; do
        if [ "$c" = "$allowed" ]; then
          skip=1
          break
        fi
      done
      if [ "$skip" -eq 0 ]; then
        printf '%s\n' "$c"
      fi
    done | sort -u
}

# One key cell from the table ("⌘+1~9", "⌘+⌥+← / →", "⌥+h/j/k/l", "F12", "¥")
# expanded into its canonical key(s), one per line: "/" alternates (sharing
# the first alternate's modifiers when the second has none of its own),
# "~" ranges and letter-list "/" slashes (no surrounding spaces) on the base
# key all become separate lines.
expand_cell() {
  local cell="$1" first second prefix base lo hi n mods_prefix part letters
  if [[ "$cell" == *" / "* ]]; then
    first="${cell%% / *}"
    second="${cell##* / }"
    if [[ "$second" != *+* && "$first" == *+* ]]; then
      mods_prefix="${first%+*}+"
      expand_cell "$first"
      expand_cell "${mods_prefix}${second}"
      return
    fi
    expand_cell "$first"
    expand_cell "$second"
    return
  fi
  base="${cell##*+}"
  if [[ "$base" == *"/"* && "$base" != "/" ]]; then
    prefix="${cell%+*}"
    if [ "$prefix" = "$cell" ]; then
      prefix=""
    else
      prefix="${prefix}+"
    fi
    local IFS='/'
    read -ra letters <<<"$base"
    for part in "${letters[@]}"; do
      canon "${prefix}${part}"
    done
    return
  fi
  if [[ "$base" == *"~"* ]]; then
    prefix="${cell%+*}"
    if [ "$prefix" = "$cell" ]; then
      prefix=""
    else
      prefix="${prefix}+"
    fi
    lo="${base%~*}"
    hi="${base#*~}"
    for ((n = lo; n <= hi; n++)); do
      canon "${prefix}${n}"
    done
    return
  fi
  canon "$cell"
}

# Canonicalize an AeroSpace binding key spec ("alt-shift-h", "alt-slash",
# "shift-down") the same way canon() does for the doc side: translate
# AeroSpace's symbol words to the literal character KEYBINDINGS.md uses,
# then hand the "+"-joined result to canon() so both sides normalize through
# the same modifier-order logic.
aerospace_canon() {
  local raw="$1" seg out="" sep=""
  local IFS='-'
  local -a segs
  read -ra segs <<<"$raw"
  for seg in "${segs[@]}"; do
    case "$seg" in
      slash) seg="/" ;;
      comma) seg="," ;;
      minus) seg="-" ;;
      equal) seg="=" ;;
      semicolon) seg=";" ;;
    esac
    out="${out}${sep}${seg}"
    sep="+"
  done
  canon "$out"
}

# The bindings actually configured in one [mode.*.binding] table of
# .aerospace.toml, one canonical key per line. $1 is the exact `[mode...]`
# header line; extraction stops at the next line starting with "[".
aerospace_configured_keys() {
  local section="$1"
  awk -v start="$section" '
    $0 == start { insection = 1; next }
    insection && /^\[/ { exit }
    insection { print }
  ' "$AEROSPACE_CONFIG" |
    grep -E '^[[:space:]]*[A-Za-z0-9_-]+[[:space:]]*=' |
    sed -E 's/^[[:space:]]*([A-Za-z0-9_-]+)[[:space:]]*=.*/\1/' |
    while IFS= read -r spec; do
      aerospace_canon "$spec"
    done | sort -u
}

# The remaps hammerspoon/init.lua makes, one canonical key per line:
# `remapKey({"alt"}, "b", ...)` gives "alt+b".
# Exits non-zero when none is found: the comparison runs from this side only,
# so an empty set would agree with any table.
hammerspoon_configured_keys() {
  local calls
  calls="$(grep -E '^[[:space:]]*remapKey\(' "$HAMMERSPOON_CONFIG")" || {
    echo "x no remapKey calls found in $HAMMERSPOON_CONFIG" >&2
    return 1
  }
  printf '%s\n' "$calls" |
    sed -E 's/^[[:space:]]*remapKey\(\{([^}]*)\},[[:space:]]*"([^"]+)".*/\1,\2/' |
    tr -d '" ' |
    tr ',' '+' |
    while IFS= read -r spec; do
      canon "$spec"
    done | sort -u
}

# tmux_canon_to <key name>: REPLY is the tmux key name without the quotes
# .tmux.conf needs around punctuation ('[', "C-M-'"), and with the doc's
# "Ctrl-s" spelled as tmux's "C-s".
# Case is kept: tmux binds m and M separately.
tmux_canon_to() {
  local k="$1"
  # A lone quote is the key itself (the doc's `prefix + "`), not quoting.
  if [ "${#k}" -gt 1 ]; then
    k="${k#[\"\']}"
    k="${k%[\"\']}"
  fi
  k="${k/#Ctrl-/C-}"
  REPLY="$k"
}

# The keys .tmux.conf binds in one key table ("prefix", "root", or a -T
# table such as "copy-mode-vi"), one per line. Every `bind-key` counts,
# including those inside if-shell strings, since each of them is a binding
# some tmux version gets; `unbind-key` does not.
tmux_configured_keys() {
  local table="$1" a b c t k
  grep -vE '^[[:space:]]*#' "$TMUX_CONFIG" |
    grep -oE '(^|[^a-z-])bind-key( -N "[^"]*")?( -r)?( -n| -T [A-Za-z-]+)? [^ ]+' |
    sed -E 's/^[^b]?bind-key( -N "[^"]*")?( -r)?//' |
    while read -r a b c; do
      case "$a" in
        -n) t=root k="$b" ;;
        -T) t="$b" k="$c" ;;
        *) t=prefix k="$a" ;;
      esac
      if [ "$t" = "$table" ]; then
        tmux_canon_to "$k"
        printf '%s\n' "$REPLY"
      fi
    done | sort -u
}

# The Key column of the markdown table between two heading lines, as raw
# cell text (one per line) — shared by every documented_keys()-style
# function below. $1/$2 are grep -E patterns matched against whole lines.
# $3, if given, is a grep -E pattern for whole rows (Key *and* Action
# columns) to drop before the Key column is extracted — matching against
# the Key column alone would be too late to see text like "(Windows only)"
# that lives in Action. $4, if given, keeps only rows matching it.
table_cells() {
  # The patterns go in by the environment: awk -v would eat their backslashes.
  START_RE="$1" STOP_RE="$2" EXCLUDE_RE="${3:-}" INCLUDE_RE="${4:-}" awk '
    $0 ~ ENVIRON["START_RE"] { insection = 1; next }
    !insection { next }
    $0 ~ ENVIRON["STOP_RE"] { exit }
    !/^\| / || /^\| (Key|Word|Command) +\|/ { next }
    ENVIRON["EXCLUDE_RE"] != "" && $0 ~ ENVIRON["EXCLUDE_RE"] { next }
    ENVIRON["INCLUDE_RE"] != "" && $0 !~ ENVIRON["INCLUDE_RE"] { next }
    {
      # A key cell can hold the | key only escaped, as \|, which must not end it.
      gsub(/\\\|/, "@PIPE@")
      if (match($0, /^\| *[^|]+\|/)) $0 = substr($0, 2, RLENGTH - 2)
      gsub(/^ +| +$/, "")
      gsub(/@PIPE@/, "|")
      print
    }
  ' "$DOC"
}

# The Terminal table's documented keys, one canonical key per line. Rows
# whose Action names a platform this script has no config for (Windows) are
# skipped — Ghostty is the macOS side only.
documented_keys() {
  table_cells '^## Terminal' '^---$' '\(Windows only\)' |
    while IFS= read -r cell; do
      expand_cell "$cell"
    done | sort -u
}

# The "## AeroSpace" table's documented keys (main binding mode), one
# canonical key per line.
aerospace_documented_keys() {
  table_cells '^## AeroSpace' '^### Service mode' |
    while IFS= read -r cell; do
      expand_cell "$cell"
    done | sort -u
}

# The "### Service mode" table's documented keys, one canonical key per
# line.
aerospace_service_documented_keys() {
  table_cells '^### Service mode' '^---$' |
    while IFS= read -r cell; do
      expand_cell "$cell"
    done | sort -u
}

# The "Text editing" table's documented keys, one canonical key per line.
# "(Windows only)" rows are skipped, as in the Terminal table.
text_editing_documented_keys() {
  table_cells '^## Text editing' '^---$' '\(Windows only\)' |
    while IFS= read -r cell; do
      expand_cell "$cell"
    done | sort -u
}

# The tmux "With prefix" table's documented keys, one per line: every
# "prefix + <key>" in a cell, so "prefix + \ (or prefix + Enter)" gives
# both. Keys in TMUX_PREFIX_BOUND_ELSEWHERE are left out.
tmux_prefix_documented_keys() {
  local key allowed skip
  table_cells '^### With prefix' '^### ' |
    grep -oE 'prefix \+ [^ ,)]+' |
    sed -E 's/^prefix \+ //' |
    while IFS= read -r key; do
      tmux_canon_to "$key"
      key="$REPLY"
      skip=0
      for allowed in "${TMUX_PREFIX_BOUND_ELSEWHERE[@]}"; do
        if [ "$key" = "$allowed" ]; then
          skip=1
          break
        fi
      done
      if [ "$skip" -eq 0 ]; then
        printf '%s\n' "$key"
      fi
    done | sort -u
}

# The tmux "Copy mode (vi)" table's documented keys, one per line.
tmux_copy_mode_documented_keys() {
  table_cells '^### Copy mode' '^---$' |
    while IFS= read -r cell; do
      tmux_canon_to "$cell"
      printf '%s\n' "$REPLY"
    done | sort -u
}

# What Ghostty sends in place of the keys it binds, one "<canonical key>=<tmux
# key>" per line: `super+digit_1=text:\x1b1` gives "cmd+1=M-1". A keybind that
# keeps the key for itself, or sends something else, gives "<canonical key>=":
# that key never reaches tmux. `unbind` gives "<canonical key>=unbind".
ghostty_tmux_keys() {
  local line trig action key char
  local meta='^text:\\x1b([^[])$'
  local arrow='^text:\\x1b\[1;3([ABCD])$'
  local csi_u='^csi:([0-9]+);(3|7)u$'
  grep -E '^keybind = ' "$GHOSTTY_CONFIG" |
    while IFS= read -r line; do
      trig="${line#keybind = }"
      action="${trig#*=}"
      trig="${trig%%=*}"
      if [[ "$action" =~ $meta ]]; then
        key="M-${BASH_REMATCH[1]}"
      elif [[ "$action" =~ $arrow ]]; then
        case "${BASH_REMATCH[1]}" in
          A) key="M-Up" ;;
          B) key="M-Down" ;;
          C) key="M-Right" ;;
          D) key="M-Left" ;;
        esac
      elif [[ "$action" =~ $csi_u ]]; then
        printf -v char '%03o' "${BASH_REMATCH[1]}"
        printf -v char '%b' "\\0$char"
        # The modifier number is 1 + Alt 2 + Ctrl 4.
        key="M-$char"
        [ "${BASH_REMATCH[2]}" -eq 7 ] && key="C-$key"
      elif [ "$action" = unbind ]; then
        key=unbind
      else
        key=""
      fi
      canon_to "$trig"
      printf '%s=%s\n' "$REPLY" "$key"
    done
}

# The keys of tmux's no-prefix tables as tmux receives them, one per line. A
# cell names the Mac key ("⌘+1~9", "⌃⌥+A / D"), its alternates in brackets
# ("(or ⌥⌘+←/→)"), or tmux's own name for it ("(M-t)").
tmux_root_documented_keys() {
  local cell part key tmux_key sent base nl=$'\n'
  sent="$nl$(ghostty_tmux_keys)$nl"
  {
    table_cells '^## tmux' '^### With prefix'
    table_cells '^### Floating pane' '^### '
  } |
    sed -e 's/⌥⌘/⌥+⌘/g; s/⌃⌥/⌃+⌥/g; s/)$//' -e 's/ (or / (/' |
    while IFS= read -r cell; do
      # Not a key: tmux reports the wheel as these two mouse events.
      if [ "$cell" = "Mouse wheel" ]; then
        printf '%s\n' WheelUpPane WheelDownPane
        continue
      fi
      while IFS= read -r part; do
        case "$part" in
          M-* | C-*) printf '%s\n' "$part" ;;
          *) expand_cell "$part" ;;
        esac
      done <<<"${cell// (/$nl}"
    done |
    while IFS= read -r key; do
      if [[ "$sent" == *"$nl$key="* ]]; then
        # Ghostty takes the last line for a key, so ## and not #.
        tmux_key="${sent##*"$nl$key="}"
        tmux_key="${tmux_key%%"$nl"*}"
        if [ "$tmux_key" != unbind ]; then
          # With nothing sent, the doc's own name stays, which no tmux bind matches.
          printf '%s\n' "${tmux_key:-$key}"
          continue
        fi
      fi
      base="${key##*+}"
      case "$base" in
        left) base="Left" ;;
        right) base="Right" ;;
        up) base="Up" ;;
        down) base="Down" ;;
      esac
      # What a key with no keybind of its own arrives as. Any other ⌘ key, and a
      # symbol with Ctrl, has no plain encoding: it stays as the doc names it.
      case "$key" in
        alt+ctrl+[a-z] | alt+ctrl+left | alt+ctrl+right | alt+ctrl+up | alt+ctrl+down)
          printf 'C-M-%s\n' "$base"
          ;;
        alt+ctrl+*) printf '%s\n' "$key" ;;
        # ⌥⌘ and a letter: the plain Meta encoding drops the ⌘.
        cmd+alt+[a-z] | alt+*) printf 'M-%s\n' "$base" ;;
        *) printf '%s\n' "$key" ;;
      esac
    done | sort -u
}

# One zsh key sequence as bindkey reads it ("^X^N", "^\\", "^[d", "\ef") in
# the doc's canonical form: each keystroke through canon(), chords joined by
# a space ("ctrl+x ctrl+n"). "^[" and "\e" are Escape, the Alt prefix.
zsh_canon() {
  local s="$1" out="" key mod
  while [ -n "$s" ]; do
    mod=""
    if [ "${s:0:2}" = '^[' ] || [ "${s:0:2}" = '\e' ]; then
      mod="alt+"
      s="${s:2}"
    fi
    if [ "${s:0:1}" = '^' ] && [ "${#s}" -ge 2 ]; then
      mod="${mod}ctrl+"
      s="${s:1}"
    fi
    # bindkey's own escape: \\ is one backslash key.
    if [ "${s:0:2}" = "\\\\" ]; then
      key="\\"
      s="${s:2}"
    else
      key="${s:0:1}"
      s="${s:1}"
    fi
    canon_to "${mod}${key}"
    out="${out:+$out }$REPLY"
  done
  printf '%s\n' "$out"
}

# The keys .zshrc binds with `bindkey KEY WIDGET` in the keymap the shell
# uses (none named, or `-M emacs` / `-M main`), one canonical key per line.
# Other options (`-e`, `-s`, `-M viins`) are not a binding the table lists.
zsh_configured_keys() {
  local line key
  local q="'"
  local re="^[[:space:]]*bindkey([[:space:]]+-M[[:space:]]+(emacs|main))?[[:space:]]+"
  re+="(\"([^\"]*)\"|${q}([^${q}]*)${q}|([^-[:space:]][^[:space:]]*))[[:space:]]"
  while IFS= read -r line; do
    [[ "$line" =~ $re ]] || continue
    if [ -n "${BASH_REMATCH[4]}" ]; then
      # Double quotes: the shell turns \\ into one backslash before bindkey.
      key="${BASH_REMATCH[4]//\\\\/\\}"
    else
      key="${BASH_REMATCH[5]}${BASH_REMATCH[6]}"
    fi
    zsh_canon "$key"
  done <"$ZSHRC" | sort -u
}

# The zsh table's documented keys, one canonical key per line. A cell is
# either alternates ("⌃+A / E") or one chord of space-separated keystrokes
# ("⌃+X ⌃+N").
zsh_documented_keys() {
  local cell part out
  local -a parts
  table_cells '^## zsh' '^### ' |
    while IFS= read -r cell; do
      if [[ "$cell" == *" / "* ]]; then
        expand_cell "$cell"
        continue
      fi
      # read -a, not an unquoted $cell: the "?" of "⌃+X ?" would glob.
      read -ra parts <<<"$cell"
      out=""
      for part in "${parts[@]}"; do
        canon_to "$part"
        out="${out:+$out }$REPLY"
      done
      printf '%s\n' "$out"
    done | sort -u
}

# The words abbr.zsh's ABBR_MAP expands, one per line: each entry line
# (indented word, then a quoted value) inside `typeset -gA ABBR_MAP=(` ...
# `)`. Exits non-zero when no entry is found, so a renamed or reshaped map
# fails instead of comparing an empty set.
abbr_configured_words() {
  awk '
    /^typeset -gA ABBR_MAP=\(/ { inmap = 1; next }
    inmap && /^[[:space:]]*\)/ { exit }
    inmap && /^[[:space:]]+[A-Za-z0-9_-]+[[:space:]]+["\047]/ { print $1; n++ }
    END { if (!n) { print "x no ABBR_MAP entries found" > "/dev/stderr"; exit 1 } }
  ' "$ABBR_CONFIG" | sort -u
}

# The Abbreviations table's documented words, backticks dropped.
abbr_documented_words() {
  table_cells '^### Abbreviations' '^### ' | tr -d '`' | sort -u
}

# The first code span in each Shell helpers row is a command name. Confirm it
# exists as a function or alias in .zshrc; ignore commented declarations.
shell_helper_configured_names() {
  awk '
    /^[[:space:]]*#/ { next }
    {
      line = $0
      sub(/^[[:space:]]+/, "", line)
      if (line ~ /^[A-Za-z_][A-Za-z0-9_-]*[[:space:]]*\(\)[[:space:]]*\{/ ||
          line ~ /^function[[:space:]]+[A-Za-z_][A-Za-z0-9_-]*([[:space:]]*\(\))?[[:space:]]*\{/) {
        name = line
        if (name ~ /^function[[:space:]]+/) sub(/^function[[:space:]]+/, "", name)
        sub(/[[:space:]]*(\(\))?[[:space:]]*\{.*$/, "", name)
        print name
      }
      if (line ~ /^alias[[:space:]]+/) {
        sub(/^alias[[:space:]]+/, "", line)
        count = split(line, aliases, /[[:space:]]+/)
        for (i = 1; i <= count; i++) {
          name = aliases[i]
          sub(/=.*/, "", name)
          if (name ~ /^[A-Za-z_][A-Za-z0-9_-]*$/) print name
        }
      }
    }
  ' "$ZSHRC" | sort -u
}

# Exits non-zero when the table has no rows: the comparison runs from this
# side only, so an empty set would agree with any .zshrc.
shell_helper_documented_names() {
  local names
  # shellcheck disable=SC2016 # sed program, not shell
  names="$(table_cells '^### Shell helpers' '^### ' |
    sed -E 's/^`([^` ]+).*/\1/' | sort -u)"
  if [ -z "$names" ]; then
    echo "x no Shell helpers rows found in $DOC" >&2
    return 1
  fi
  printf '%s\n' "$names"
}

# Populate NVIM_LUA_FILES with every readable .lua file under $NVIM_DIR,
# skipping dangling symlinks (e.g. usage_tsv.lua in a `cp -r` copy).
nvim_lua_files_load() {
  local f
  NVIM_LUA_FILES=()
  while IFS= read -r f; do
    if [ -f "$f" ]; then
      NVIM_LUA_FILES+=("$f")
    fi
  done < <(find "$NVIM_DIR" -name '*.lua' 2>/dev/null | sort)
  if [ "${#NVIM_LUA_FILES[@]}" -eq 0 ]; then
    NVIM_LUA_FILES=(/dev/null)
  fi
}

# The leader keys config/nvim's Lua maps, one "Space+<keys>" per line:
# every `'<leader>xx'` lhs of a `vim.keymap.set` line, and a
# `'<leader>' .. i` lhs expanded over the `for i = lo, hi do` above it.
# Exits non-zero when none is found, so a moved config fails instead of
# comparing an empty set.
nvim_configured_leader_keys() {
  nvim_lua_files_load
  awk '
      /^[[:space:]]*--/ { next }
      match($0, /for [A-Za-z_]+ = [0-9]+, *[0-9]+ do/) {
        split(substr($0, RSTART + 4, RLENGTH - 7), f, /[ =,]+/)
        var = f[1]; lo = f[2]; hi = f[3]
      }
      /keymap\.set\(/ && match($0, /["\047]<leader>[^"\047]*["\047]( \.\. [A-Za-z_]+)?/) {
        lhs = substr($0, RSTART + 9, RLENGTH - 9)
        if (lhs ~ / \.\. /) {
          split(lhs, g, /["\047] \.\. /)
          if (g[2] != var) { print "x cannot expand <leader> .. " g[2] > "/dev/stderr"; bad = 1; next }
          for (n = lo; n <= hi; n++) { print "Space+" g[1] n; found++ }
        } else {
          print "Space+" substr(lhs, 1, length(lhs) - 1); found++
        }
      }
      END {
        if (!found) print "x no <leader> maps found under the Neovim config" > "/dev/stderr"
        if (!found || bad) exit 1
      }
    ' "${NVIM_LUA_FILES[@]}" | sort -u
}

# The Space keys the Neovim tables name, one "Space+<keys>" per line. A cell
# holds alternates ("Space+n / p", "Space+dr / Space+dl", the second sharing
# the first's Space when it has none of its own) and "~" ranges
# ("Space+1~6").
nvim_documented_leader_keys() {
  local cell part keys lo hi n
  # A variable, not $'\n' inside the expansion: bash 3.2 keeps that literal.
  local nl=$'\n'
  table_cells '^## Neovim' '^---$' |
    grep -E '(^|[ /])Space\+' |
    while IFS= read -r cell; do
      while IFS= read -r part; do
        keys="${part#Space+}"
        if [[ "$keys" == *"~"* ]]; then
          lo="${keys%~*}"
          hi="${keys#*~}"
          for ((n = lo; n <= hi; n++)); do
            printf 'Space+%s\n' "$n"
          done
        else
          printf 'Space+%s\n' "$keys"
        fi
      done <<<"${cell// \/ /$nl}"
    done | sort -u
}

# nvim_canon_to <lhs>: REPLY is a Neovim lhs in canonical form. A single
# bracketed key spec (<C-h>, <F5>, <S-F11>) normalizes through canon_to to
# match KEYBINDINGS.md's modifier notation; plain key sequences (gd, gD) keep
# their case because Neovim binds lowercase and uppercase separately.
nvim_canon_to() {
  local raw="$1" inner spec=""
  if [[ "$raw" == "<"*">" && "${#raw}" -gt 2 ]]; then
    inner="${raw#<}"
    inner="${inner%>}"
    if [[ "$inner" != *"<"* && "$inner" != *">"* ]]; then
      while [[ "$inner" == [CcSsMmAaDd]-?* ]]; do
        case "${inner:0:1}" in
          C | c) spec="${spec}ctrl+" ;;
          S | s) spec="${spec}shift+" ;;
          M | m | A | a) spec="${spec}alt+" ;;
          D | d) spec="${spec}cmd+" ;;
        esac
        inner="${inner:2}"
      done
      canon_to "${spec}${inner}"
      return
    fi
  fi
  REPLY="$raw"
}

# nvim_doc_canon_to <token>: REPLY is one Neovim KEYBINDINGS.md token in the
# same canonical form as nvim_canon_to. Modifier combos, F-keys and named
# special keys normalize through canon_to; plain key sequences keep their case.
nvim_doc_canon_to() {
  local tok="$1"
  local fkey_re='^[Ff][0-9]+$'
  if [[ "$tok" == *+* ]] || [[ "$tok" =~ $fkey_re ]]; then
    canon_to "$tok"
    return
  fi
  case "$tok" in
    Esc | Tab | Enter | Space | Backspace | Left | Right | Up | Down)
      canon_to "$tok"
      return
      ;;
  esac
  REPLY="$tok"
}

# One key cell from a Neovim table expanded into its canonical non-leader
# key(s), one per line: " / " alternates (sharing the preceding alternate's
# modifiers when a later one has none of its own) and unspaced "/" base lists
# ("⌃+h/j/k/l") become separate lines. Space+ (leader) entries are skipped
# because nvim_documented_leader_keys covers them.
expand_nvim_cell() {
  local cell="$1" part base prefix mods_prefix="" item
  local nl=$'\n'
  local -a items
  while IFS= read -r part; do
    if [[ "$part" == *+* ]]; then
      mods_prefix="${part%+*}+"
    elif [ -n "$mods_prefix" ]; then
      part="${mods_prefix}${part}"
    fi
    if [[ "$part" == Space+* ]]; then
      continue
    fi
    base="${part##*+}"
    if [[ "$base" == *"/"* && "$base" != "/" ]]; then
      prefix="${part%+*}"
      if [ "$prefix" = "$part" ]; then
        prefix=""
      else
        prefix="${prefix}+"
      fi
      IFS='/' read -ra items <<<"$base"
      for item in ${items[@]+"${items[@]}"}; do
        nvim_doc_canon_to "${prefix}${item}"
        printf '%s\n' "$REPLY"
      done
    else
      nvim_doc_canon_to "$part"
      printf '%s\n' "$REPLY"
    fi
  done <<<"${cell// \/ /$nl}"
}

# Non-leader Neovim maps for one covered group ("window", "goto", or "debug"),
# one canonical key per line. Recognizes both direct `vim.keymap.set(...)`
# calls and calls through a file-local helper such as `plugins/lsp.lua`'s
# `local function map(lhs, fn, desc)`. Exits non-zero when none is found, so a
# moved or reshaped config fails instead of comparing an empty set.
nvim_configured_non_leader_keys() {
  local kind="$1" lhs
  nvim_lua_files_load
  awk -v kind="$kind" '
    BEGIN {
      q = "(\"[^\"]+\"|\047[^\047]+\047)"
      mode = "(" q "|[{][^}]+[}])"
      ks_prefix = "keymap\\.set\\([[:space:]]*" mode "[[:space:]]*,[[:space:]]*"
      ks_re = ks_prefix q "[[:space:]]*,"
      fn_re = "local[[:space:]]+function[[:space:]]+[A-Za-z_][A-Za-z0-9_]*"
      fn_re = fn_re "[[:space:]]*\\([[:space:]]*[A-Za-z_][A-Za-z0-9_]*"
    }
    FNR == 1 {
      helper = ""
      cand = ""
      cand_param = ""
    }
    /^[[:space:]]*--/ { next }
    {
      if (cand == "" && match($0, fn_re)) {
        sig = substr($0, RSTART, RLENGTH)
        sub(/^local[[:space:]]+function[[:space:]]+/, "", sig)
        split(sig, p, /[[:space:]]*\([[:space:]]*/)
        cand = p[1]
        cand_param = p[2]
      }
      if (cand != "") {
        if ($0 ~ /keymap\.set\(/ &&
            $0 ~ (",[[:space:]]*" cand_param "[[:space:]]*,")) {
          helper = cand
          cand = ""
          cand_param = ""
          next
        }
        if ($0 ~ /(^|[[:space:]])end([[:space:]]|$)/) {
          cand = ""
          cand_param = ""
          next
        }
      }

      lhs = ""
      rhs = ""
      if ($0 ~ /keymap\.set\(/ && match($0, ks_re)) {
        call = substr($0, RSTART, RLENGTH)
        rhs = substr($0, RSTART + RLENGTH)
        sub(ks_prefix, "", call)
        sub(/[[:space:]]*,$/, "", call)
        lhs = substr(call, 2, length(call) - 2)
      } else if (helper != "") {
        h_prefix = "^[[:space:]]*" helper "[[:space:]]*\\([[:space:]]*"
        h_re = h_prefix q "[[:space:]]*,"
        if (match($0, h_re)) {
          call = substr($0, RSTART, RLENGTH)
          rhs = substr($0, RSTART + RLENGTH)
          sub(h_prefix, "", call)
          sub(/[[:space:]]*,$/, "", call)
          lhs = substr(call, 2, length(call) - 2)
        }
      }

      if (lhs == "" || lhs ~ /^<[Ll][Ee][Aa][Dd][Ee][Rr]>/) next

      rhs_arg = rhs
      if (rhs_arg !~ /^[[:space:]]*function[[:space:]]*\(/) {
        sub(/,.*/, "", rhs_arg)
      }

      hit = 0
      if (kind == "window") {
        if (rhs_arg ~ /<[Cc]-[Ww]>/ || rhs_arg ~ /wincmd/) hit = 1
      } else if (kind == "goto") {
        if (FILENAME ~ /(^|\/)lsp\.lua$/ || rhs_arg ~ /vim\.lsp\.buf\./) hit = 1
      } else if (kind == "debug") {
        if (FILENAME ~ /(^|\/)dap\.lua$/ ||
            lhs ~ /^<([CcSsMmAaDd]-)*[Ff][0-9]+>$/) hit = 1
      }
      if (hit) {
        print lhs
        found++
      }
    }
    END {
      if (!found) {
        print "x no " kind " maps found under the Neovim config" > "/dev/stderr"
        exit 1
      }
    }
  ' "${NVIM_LUA_FILES[@]}" |
    while IFS= read -r lhs; do
      nvim_canon_to "$lhs"
      printf '%s\n' "$REPLY"
    done | sort -u
}

# The Neovim window-navigation keys documented in "### Windows / buffers / tools".
nvim_documented_window_keys() {
  local cell
  table_cells '^### Windows / buffers' '^### |^---$' '^\| *Space\+' '[Ww]indow' |
    while IFS= read -r cell; do
      expand_nvim_cell "$cell"
    done | sort -u
}

# The Neovim LSP go-to keys documented in "### LSP / completion"
# (excluding nvim builtins and insert-mode completion keys).
nvim_documented_goto_keys() {
  local cell
  table_cells '^### LSP' '^### |^---$' '\(nvim builtin\)|\(insert\)|^\| *Space\+' |
    while IFS= read -r cell; do
      expand_nvim_cell "$cell"
    done | sort -u
}

# The non-leader debug keys documented in "### Debug (nvim-dap)".
nvim_documented_debug_keys() {
  local cell
  table_cells '^### Debug' '^### |^---$' '^\| *Space\+' |
    while IFS= read -r cell; do
      expand_nvim_cell "$cell"
    done | sort -u
}

# Prints one line per configured key with no documented row. $1/$3 name the
# two sides for the message; $2/$4 are their newline-separated canonical key
# sets.
compare_config_to_doc() {
  local config_name="$1" config_keys="$2" doc_name="$3" doc_keys="$4"
  local key found=0
  while IFS= read -r key; do
    echo "x $config_name binds '$key' but $doc_name has no row for it"
    found=1
  done < <(keys_missing_from "$doc_keys" "$config_keys")
  return "$found"
}

# The non-empty lines of $2 that are not a whole line of $1, in $2's order.
# No grep: this runs twice per table, and the sets are short.
keys_missing_from() {
  local key nl=$'\n'
  while IFS= read -r key; do
    [ -n "$key" ] || continue
    [[ "$nl$1$nl" == *"$nl$key$nl"* ]] || printf '%s\n' "$key"
  done <<<"$2"
}

# compare_config_to_doc, plus one line per documented key no config binds.
# $5, if given, holds keys bound somewhere this script does not parse: a
# row for one needs no config, but the config binding one still needs a row.
compare_keys() {
  local config_name="$1" config_keys="$2" doc_name="$3" doc_keys="$4"
  local bound_elsewhere="${5:-}"
  local key found=0
  compare_config_to_doc "$1" "$2" "$3" "$4" || found=1
  while IFS= read -r key; do
    echo "x $doc_name names '$key' but no $config_name binds it"
    found=1
  done < <(keys_missing_from "$config_keys"$'\n'"$bound_elsewhere" "$doc_keys")
  return "$found"
}

rc=0

# Two ways to call a reader. One that only prints keys is a "$(...)" argument:
# if it finds none, the comparison reports every key of the other side. One that
# also exits non-zero with its own message is read into a variable first, because
# the status of a "$(...)" argument is dropped.

compare_keys "Ghostty" "$(configured_keys)" \
  "KEYBINDINGS.md's Terminal table" "$(documented_keys)" || rc=1

compare_keys "AeroSpace's main binding mode" "$(aerospace_configured_keys '[mode.main.binding]')" \
  "KEYBINDINGS.md's AeroSpace table" "$(aerospace_documented_keys)" || rc=1

compare_keys "AeroSpace's service binding mode" "$(aerospace_configured_keys '[mode.service.binding]')" \
  "KEYBINDINGS.md's Service mode table" "$(aerospace_service_documented_keys)" || rc=1

compare_keys ".tmux.conf's prefix table" "$(tmux_configured_keys prefix)" \
  "KEYBINDINGS.md's tmux With prefix table" "$(tmux_prefix_documented_keys)" || rc=1

compare_keys ".tmux.conf's copy-mode-vi table" "$(tmux_configured_keys copy-mode-vi)" \
  "KEYBINDINGS.md's tmux Copy mode table" "$(tmux_copy_mode_documented_keys)" || rc=1

compare_keys ".tmux.conf's root table" "$(tmux_configured_keys root)" \
  "KEYBINDINGS.md's tmux no-prefix tables" "$(tmux_root_documented_keys)" || rc=1

# One direction only: the rest of that table is macOS built-in, which no
# config here binds, as its Source line declares.
hammerspoon_keys="$(hammerspoon_configured_keys)" || rc=1
compare_config_to_doc "Hammerspoon" "$hammerspoon_keys" \
  "KEYBINDINGS.md's Text editing table" "$(text_editing_documented_keys)" || rc=1

compare_keys ".zshrc's bindkey" "$(zsh_configured_keys)" \
  "KEYBINDINGS.md's zsh table" "$(zsh_documented_keys)" \
  "$(printf '%s\n' "${ZSH_BOUND_ELSEWHERE[@]}")" || rc=1

abbr_words="$(abbr_configured_words)" || rc=1
compare_keys "abbr.zsh's ABBR_MAP" "$abbr_words" \
  "KEYBINDINGS.md's Abbreviations table" "$(abbr_documented_words)" || rc=1

shell_helpers="$(shell_helper_documented_names)" || rc=1
while IFS= read -r helper; do
  echo "x KEYBINDINGS.md's Shell helpers table names '$helper' but .zshrc defines no function or alias"
  rc=1
done < <(keys_missing_from "$(shell_helper_configured_names)" "$shell_helpers")

nvim_keys="$(nvim_configured_leader_keys)" || rc=1
compare_keys "config/nvim's keymaps" "$nvim_keys" \
  "KEYBINDINGS.md's Neovim section" "$(nvim_documented_leader_keys)" \
  "$(printf '%s\n' "${NVIM_LEADER_BOUND_ELSEWHERE[@]}")" || rc=1

nvim_window_keys="$(nvim_configured_non_leader_keys window)" || rc=1
compare_keys "config/nvim's window keymaps" "$nvim_window_keys" \
  "KEYBINDINGS.md's Neovim Windows table" "$(nvim_documented_window_keys)" || rc=1

nvim_goto_keys="$(nvim_configured_non_leader_keys goto)" || rc=1
compare_keys "config/nvim's LSP keymaps" "$nvim_goto_keys" \
  "KEYBINDINGS.md's Neovim LSP table" "$(nvim_documented_goto_keys)" || rc=1

nvim_debug_keys="$(nvim_configured_non_leader_keys debug)" || rc=1
compare_keys "config/nvim's debug keymaps" "$nvim_debug_keys" \
  "KEYBINDINGS.md's Neovim Debug table" "$(nvim_documented_debug_keys)" || rc=1

exit "$rc"
