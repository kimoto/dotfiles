#!/bin/bash
# The commit author in an agent container, from setup_agent.sh and from the
# SessionStart refresh: set by a script rather than by each agent passing
# `-c user.*`, since an instruction can be forgotten and this cannot.
# Included, not linked: the container's ~/.gitconfig holds the platform's
# signing and proxy settings, which the workstation .gitconfig would replace.

set -uo pipefail

BASE_DIR=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
source="$BASE_DIR/.gitconfig.agent"
global="$HOME/.gitconfig"

if [ -L "$global" ]; then
  echo "[cloud-setup] MISS git identity: $global is a symlink; left alone" >&2
  exit 1
fi
if ! grep -qxF "$source" < <(git config --global --get-all include.path 2>/dev/null); then
  git config --global --add include.path "$source" || true
fi
want=$(git config --file "$source" author.email)
# git var, not the config value: it is what a commit will carry, so an
# [author] git ignores or a GIT_AUTHOR_EMAIL in the environment shows here.
if [ -n "$want" ] && [[ "$(git var GIT_AUTHOR_IDENT 2>/dev/null)" == *"<$want>"* ]]; then
  echo "[cloud-setup] ok   git identity"
else
  echo "[cloud-setup] MISS git identity" >&2
  exit 1
fi
