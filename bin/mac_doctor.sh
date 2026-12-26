#!/bin/bash

# Lists what this Mac lacks compared with the repo (dotfiles checkout behind,
# Brewfile.macos apps, Hammerspoon Spoons not loaded) and offers to fix each
# with y/n. Typed by hand on a managed Mac, so the name is short (zsh: mac-doctor)
# and one run covers everything. Exits 1 while anything is missing.
#
# Reads answers from stdin (the lists are read on fd 3, or an answer would eat them);
# at EOF every answer is "no", so a pipe or an agent gets the report only.
# MAC_DOCTOR_* variables are the test seams.

set -u

REPO_DIR=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd) || exit 1
HOME_DIR="${MAC_DOCTOR_HOME:-$HOME}"
APPS_DIRS="${MAC_DOCTOR_APPS_DIRS:-/Applications:$HOME_DIR/Applications}"
LOCAL_LUA="$HOME_DIR/.hammerspoon.local"

# "App name|cask". Both are in Brewfile.macos, so brew bundle agrees with this list.
APPS="Hammerspoon|hammerspoon
Ice|jordanbaird-ice"

# "Spoon|line appended to ~/.hammerspoon.local": each Spoon's documented minimal
# opt-in, so neither line depends on a local the other defines.
SPOONS='Curtain|hs.loadSpoon("Curtain"):start()
Notices|hs.loadSpoon("Notices"):start()'

problems=0
unchecked=0
reload_needed=0

ask() {
  local answer=""
  printf '  %s [y/N] ' "$1"
  read -r answer || answer=""
  [ -n "$answer" ] || printf '\n'
  case "$answer" in y|Y|yes) return 0 ;; *) return 1 ;; esac
}

ok() { printf 'OK    %s\n' "$1"; }
miss() { printf 'MISS  %s\n' "$1"; problems=$((problems + 1)); }
# Not looked at is neither fine nor missing: it leaves the exit code alone but is never "All good".
skip() { printf 'SKIP  %s\n' "$1"; unchecked=$((unchecked + 1)); }

app_present() {
  local dir old_ifs="$IFS"
  IFS=:
  for dir in $APPS_DIRS; do
    [ -d "$dir/$1.app" ] && { IFS="$old_ifs"; return 0; }
  done
  IFS="$old_ifs"
  return 1
}

check_repo() {
  # A copy that is not a checkout has nothing to compare.
  [ -e "$REPO_DIR/.git" ] || return 0
  local err
  err=$(git -C "$REPO_DIR" rev-parse --is-inside-work-tree 2>&1 >/dev/null) \
    || { skip "dotfiles: git could not answer, not compared (${err%%$'\n'*})"; return 0; }
  [ -n "${MAC_DOCTOR_PULLED:-}" ] && return 0
  # A person waits on this, so a dead network gives up after ~10 s, never asks for a password.
  GIT_TERMINAL_PROMPT=0 git -C "$REPO_DIR" -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=10 \
    fetch -q origin 2>/dev/null || { skip "dotfiles: offline, not compared"; return 0; }
  local counts behind ahead
  # A branch that was never pushed and a detached HEAD both have no upstream.
  counts=$(git -C "$REPO_DIR" rev-list --left-right --count "@{upstream}...HEAD" 2>/dev/null) \
    || { skip "dotfiles: no upstream branch, not compared"; return 0; }
  behind=${counts%%[[:space:]]*}
  ahead=${counts##*[[:space:]]}
  if [ "$behind" -gt 0 ] && [ "$ahead" -gt 0 ]; then
    miss "dotfiles has $ahead local commits and is $behind behind: pull by hand"
  elif [ "$behind" -gt 0 ]; then
    miss "dotfiles is $behind commits behind"
    if ask "git pull --ff-only, then run again?"; then
      if git -C "$REPO_DIR" pull --ff-only; then MAC_DOCTOR_PULLED=1 exec "$0" "$@"; fi
      echo "  pull failed"
    fi
  else
    ok "dotfiles is up to date"
  fi
}

check_apps() {
  local name cask
  while IFS='|' read -r name cask <&3; do
    [ -n "$name" ] || continue
    if app_present "$name"; then
      ok "$name.app"
    else
      miss "$name.app is not installed"
      if ! command -v brew >/dev/null 2>&1; then
        echo "  brew is not installed, so it cannot be offered"
      elif ask "brew install --cask $cask?"; then
        brew install --cask "$cask" || echo "  install failed"
      fi
    fi
  done 3<<EOF2
$APPS
EOF2
}

check_spoons() {
  local name line
  while IFS='|' read -r name line <&3; do
    [ -n "$name" ] || continue
    if [ ! -d "$REPO_DIR/hammerspoon/Spoons/$name.spoon" ]; then
      miss "Spoon $name is not in this checkout (pull first)"
    elif grep -v '^[[:space:]]*--' "$LOCAL_LUA" 2>/dev/null | grep -q "loadSpoon(\"$name\")"; then
      ok "Spoon $name is loaded by ~/.hammerspoon.local"
    else
      miss "Spoon $name is not loaded by ~/.hammerspoon.local"
      if grep -q '^[[:space:]]*return' "$LOCAL_LUA" 2>/dev/null; then
        echo "  ~/.hammerspoon.local has a top-level return; add this line above it: $line"
      elif ask "append its loadSpoon line?"; then
        # A last line without its newline would swallow the appended code (or end in a comment).
        [ -s "$LOCAL_LUA" ] && [ -n "$(tail -c1 "$LOCAL_LUA")" ] && echo >>"$LOCAL_LUA"
        printf '%s\n' "$line" >>"$LOCAL_LUA" && reload_needed=1
      fi
    fi
  done 3<<EOF2
$SPOONS
EOF2
}

# Caps Lock -> Hyper is set outside the repo (nothing here writes it), so it is
# only reported: any Karabiner process (its names changed between versions), or a
# hidutil remap of Caps Lock (0x700000039 = 30064771129).
check_hyper() {
  if pgrep -if karabiner >/dev/null 2>&1 \
    || hidutil property --get UserKeyMapping 2>/dev/null | grep -q 30064771129; then
    ok "Caps Lock remap found"
  else
    miss "no Caps Lock remap found (Karabiner / hidutil): Caps Lock+T needs it"
  fi
}

check_repo "$@"
check_apps
check_spoons
check_hyper

if [ "$reload_needed" = 1 ]; then
  open -g hammerspoon://reload 2>/dev/null && echo "Hammerspoon reloaded"
fi
if [ "$problems" -gt 0 ]; then
  echo "$problems item(s) need attention"
  exit 1
elif [ "$unchecked" -gt 0 ]; then
  echo "Nothing missing, but $unchecked item(s) not checked"
else
  echo "All good"
fi
