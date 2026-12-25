#!/bin/sh

set -eu
# Same rule as mkworld.sh: traced in CI or with MKWORLD_TRACE=1, quiet otherwise.
if [ -n "${CI:-}" ] || [ "${MKWORLD_TRACE:-0}" = 1 ]; then
    set -x
fi

BASE_DIR=$(cd "$(dirname "$(readlink -f "$0")")/.."; pwd)

cd "$HOME"

# A second run replaces only links. Keep earlier backups even if two
# installations happen in the same second.
link_home() {
    if [ ! -L "$2" ] && [ -e "$2" ]; then
        backup="$HOME/${2#./}.bak.$(date +%Y%m%d%H%M%S)"
        candidate=$backup
        n=0
        while [ -e "$candidate" ] || [ -L "$candidate" ]; do
            n=$((n + 1))
            candidate="$backup.$n"
        done
        mv "$2" "$candidate"
        printf 'Backed up %s to %s\n' "$2" "$candidate"
    fi
    ln -nsf "$1" "$2"
}

link_home "$BASE_DIR/bin/" ./bin
link_home "$BASE_DIR/config" ./.config
link_home "$BASE_DIR/hammerspoon" ./.hammerspoon
link_home "$BASE_DIR/mysqlsh" ./.mysqlsh
link_home "$BASE_DIR/.vim" ./.vim
link_home "$BASE_DIR/.inputrc" ./.inputrc
link_home "$BASE_DIR/.editrc" ./.editrc
link_home "$BASE_DIR/.bashrc" ./.bashrc
link_home "$BASE_DIR/.gdbinit" ./.gdbinit
link_home "$BASE_DIR/.gitconfig" ./.gitconfig
link_home "$BASE_DIR/.gitconfig.default_user" ./.gitconfig.default_user
link_home "$BASE_DIR/.gitignore" ./.gitignore
link_home "$BASE_DIR/.gitmessage" ./.gitmessage
link_home "$BASE_DIR/.tmux.conf" ./.tmux.conf
link_home "$BASE_DIR/.zshrc" ./.zshrc
link_home "$BASE_DIR/.irbrc" ./.irbrc
link_home "$BASE_DIR/.vimrc" ./.vimrc
link_home "$BASE_DIR/.aerospace.toml" ./.aerospace.toml

# Codex keeps machine-specific settings and runtime state in ~/.codex.
# Preserve existing configs; only a missing config gets our shared defaults.
mkdir -p ./.codex
if [ ! -e ./.codex/config.toml ] && [ ! -L ./.codex/config.toml ]; then
    ln -s "$BASE_DIR/codex/config.toml" ./.codex/config.toml
elif [ "$(readlink -f ./.codex/config.toml)" != "$BASE_DIR/codex/config.toml" ]; then
    echo "Preserving existing Codex config; merge defaults from $BASE_DIR/codex/config.toml" >&2
fi

# Share Claude user guidance without replacing an existing Codex instruction file.
if [ ! -e ./.codex/AGENTS.md ] && [ ! -L ./.codex/AGENTS.md ]; then
    ln -s "$BASE_DIR/codex/AGENTS.md" ./.codex/AGENTS.md
elif [ "$(readlink -f ./.codex/AGENTS.md)" != "$BASE_DIR/codex/AGENTS.md" ]; then
    echo "Preserving existing Codex instructions; merge $BASE_DIR/codex/AGENTS.md" >&2
fi

# Claude Code user rules. ~/.claude/rules/ is a conf.d: every .md under it
# loads into every session. Each source repo links its own subdirectory, so
# another repo can keep its rules there too — only our own entry is linked.
# ~/.claude itself is never linked: it also holds runtime state (transcripts,
# sessions, plugin caches).
mkdir -p ./.claude/rules
link_home "$BASE_DIR/claudecode/rules" ./.claude/rules/dotfiles
# rules-workstation describes what mklink itself sets up (.zshrc aliases,
# noclobber), so it is linked only here; a container never ran mklink and would
# pay for it in every session while every line of it is false there.
link_home "$BASE_DIR/claudecode/rules-workstation" ./.claude/rules/dotfiles-workstation

# claudecode/rules-cloud describes what a container lacks, so every line of it
# is false on the machine this script is setting up. bin/link_claude_dir.sh
# --cloud is the only thing that puts it here, and the only other thing that
# knows the name, so a $HOME that was once a container keeps it until here.
if [ -L ./.claude/rules/dotfiles-cloud ]; then
    rm -f ./.claude/rules/dotfiles-cloud
fi

# Only while it still points here: that path holds this machine's own settings.
if [ "$(readlink -f ./.claude/settings.json 2>/dev/null)" = "$BASE_DIR/claudecode/settings-cloud.json" ]; then
    rm -f ./.claude/settings.json
fi

# Claude Code user skills. Unlike rules/, ~/.claude/skills/ also holds skills
# installed by other tools, so each of ours is linked by name — never the
# directory — and an existing real directory under that name is theirs.
# claudecode/skills/ is the list: adding a skill is adding its directory.
mkdir -p ./.claude/skills
for skill in "$BASE_DIR"/claudecode/skills/*/; do
    [ -d "$skill" ] || continue
    dest="./.claude/skills/$(basename "$skill")"
    if [ -e "$dest" ] && [ ! -L "$dest" ]; then
        echo "$HOME/.claude/skills/$(basename "$skill") is not ours; left alone" >&2
        continue
    fi
    ln -nsf "${skill%/}" "$dest"
done

# Subagents, by the same rule as skills; each is a single file.
mkdir -p ./.claude/agents
for agent in "$BASE_DIR"/claudecode/agents/*.md; do
    [ -f "$agent" ] || continue
    dest="./.claude/agents/$(basename "$agent")"
    if [ -e "$dest" ] && [ ! -L "$dest" ]; then
        echo "$HOME/.claude/agents/$(basename "$agent") is not ours; left alone" >&2
        continue
    fi
    ln -nsf "$agent" "$dest"
done

"$BASE_DIR/bin/prune_claude_links.sh" "$HOME/.claude"

# claude-hud's look. Only the file: the directory also holds its caches. A real
# file there is this machine's until someone moves it in by hand.
mkdir -p ./.claude/plugins/claude-hud
if [ -e ./.claude/plugins/claude-hud/config.json ] && [ ! -L ./.claude/plugins/claude-hud/config.json ]; then
    echo "$HOME/.claude/plugins/claude-hud/config.json is not ours; left alone" >&2
else
    ln -nsf "$BASE_DIR/claudecode/claude-hud/config.json" ./.claude/plugins/claude-hud/config.json
fi
