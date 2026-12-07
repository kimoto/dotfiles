#!/bin/bash

# Lists what this Mac lacks compared with the repo (dotfiles checkout behind,
# Brewfile.macos apps, Hammerspoon Spoons not loaded) and offers to fix each
# with y/n. Typed by hand on a managed Mac, so the name is short (zsh: mac-doctor)
# and one run covers everything.
#
# Reads answers from stdin (the lists are read on fd 3, or an answer would eat them); at EOF every answer is "no", so a pipe or an agent
# gets the report only. MAC_DOCTOR_* variables are the test seams.

set -u

REPO_DIR=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd) || exit 1
HOME_DIR="${MAC_DOCTOR_HOME:-$HOME}"
APPS_DIRS="${MAC_DOCTOR_APPS_DIRS:-/Applications:$HOME_DIR/Applications}"
LOCAL_LUA="$HOME_DIR/.hammerspoon.local"

# "App name|cask". Both are in Brewfile.macos, so brew bundle agrees with this list.
APPS="Hammerspoon|hammerspoon
Ice|jordanbaird-ice"

# "Spoon|line appended to ~/.hammerspoon.local". Notices hooks the curtain, so it
# comes after it and tolerates the curtain being absent.
SPOONS='Curtain|local curtain = hs.loadSpoon("Curtain"); curtain:start()
Notices|local notices = hs.loadSpoon("Notices"); notices:start(); if curtain then notices:afterCurtain(curtain, nil) end'

problems=0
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
  # No fetch when the checkout is not a git work tree (nothing to compare).
  git -C "$REPO_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 0
  [ -n "${MAC_DOCTOR_PULLED:-}" ] && return 0
  git -C "$REPO_DIR" fetch -q origin 2>/dev/null || { ok "dotfiles: offline, not compared"; return 0; }
  local behind
  behind=$(git -C "$REPO_DIR" rev-list --count HEAD..@{upstream} 2>/dev/null || echo 0)
  if [ "$behind" -gt 0 ]; then
    miss "dotfiles is $behind commits behind"
    if ask "git pull --ff-only, then run again?"; then
      git -C "$REPO_DIR" pull --ff-only && MAC_DOCTOR_PULLED=1 exec "$0" "$@"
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
    elif grep -q "loadSpoon(\"$name\")" "$LOCAL_LUA" 2>/dev/null; then
      ok "Spoon $name is loaded by ~/.hammerspoon.local"
    else
      miss "Spoon $name is not loaded by ~/.hammerspoon.local"
      if ask "append its loadSpoon line?"; then
        printf '%s\n' "$line" >>"$LOCAL_LUA" && reload_needed=1
      fi
    fi
  done 3<<EOF2
$SPOONS
EOF2
}

# Caps Lock -> Hyper is set outside the repo (nothing here writes it), so it is
# only reported: Karabiner running, or a hidutil remap of Caps Lock (0x700000039).
check_hyper() {
  if pgrep -x karabiner_grabber >/dev/null 2>&1 \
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
[ "$problems" -eq 0 ] && echo "All good" || echo "$problems item(s) need attention"
