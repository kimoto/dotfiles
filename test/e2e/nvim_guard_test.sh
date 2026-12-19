#!/bin/bash
# Fast guard test for the Neovim config: on a machine with NO plugins installed
# and no network, the hand-edited plugin-free Lua config (config/nvim/lua/
# kimoto/basic_config.lua and keymaps.lua) must load cleanly in a real headless
# nvim and actually apply the options and maps it sets.
#
# Scope note: init.lua's require('kimoto/setup_plugin') clones
# dozens of plugins from GitHub on first start, and the
# per-plugin requires that follow it (lualine, gitsigns, telescope, ...) all need
# those plugins present. None of that is hermetic, so the full init.lua startup
# is covered by test/e2e/nvim_loading_test.sh (its own CI job, with the plugin tree
# cached), not here. What this guards cheaply is the
# pure-config layer we actually hand-edit: basic_config.lua and keymaps.lua are
# plain vim.opt/keymap Lua with no plugin dependency. This loads exactly those
# modules (via a minimal init that only adds config/nvim to the runtimepath,
# and sets mapleader the way init.lua does before them) and asserts
# both that it produces no Lua/Vim errors AND that its options really took effect
# — a typo'd option name would otherwise fail silently. This is the nvim analogue
# of test/e2e/vim_guard_test.sh.
set -euo pipefail

die() { echo "CI error: $*" >&2; exit 1; }

# Prefer a Homebrew nvim (newer) when the shellenv is available.
# shellcheck source=bin/brew_lib.sh
. "$(dirname "$(readlink -f "$0")")/../../bin/brew_lib.sh"
load_brew

command -v nvim >/dev/null 2>&1 || die "nvim not installed"
REPO="$PWD"
CONFIG="$REPO/config/nvim/lua/kimoto/basic_config.lua"
[ -f "$CONFIG" ] || die "no basic_config.lua at $CONFIG"
echo "== $(nvim --version | head -1) =="

# Isolated HOME + XDG dirs: even though we never require setup_plugin (the
# network bootstrap), point nvim's config/data/state/cache at a throwaway tree so
# a stray write can't touch the real environment and the run is reproducible.
HOME_DIR="$(mktemp -d)"
cleanup() { rm -rf "$HOME_DIR" 2>/dev/null || true; }
trap cleanup EXIT
export XDG_CONFIG_HOME="$HOME_DIR/.config"
export XDG_DATA_HOME="$HOME_DIR/.local/share"
export XDG_STATE_HOME="$HOME_DIR/.local/state"
export XDG_CACHE_HOME="$HOME_DIR/.cache"
mkdir -p "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME"

# Minimal init that loads ONLY the plugin-free modules — not init.lua, so the
# plugin clones and the per-plugin requires never run. keymaps.lua qualifies
# too: it is plain vim.keymap.set with no plugin dependency, and init.lua sets
# mapleader before requiring it, so the harness does the same.
INIT="$HOME_DIR/init.lua"
cat > "$INIT" <<EOF
vim.opt.runtimepath:append('$REPO/config/nvim')
vim.g.mapleader = ' '
require('kimoto/basic_config')
require('kimoto/keymaps')
EOF

# Headless: source the config, then dump :messages and the resulting option
# values into a file we can assert on. The probes go through a sourced file,
# not one -c per probe: nvim rejects more than 10 "-c command" arguments.
msgs="$HOME_DIR/messages.txt"
probe="$HOME_DIR/probe.vim"
cat >"$probe" <<PROBE
set nomore
redir! > $msgs
silent messages
silent echo "TABSTOP=" . &tabstop
silent echo "SHIFTWIDTH=" . &shiftwidth
silent echo "EXPANDTAB=" . (&expandtab ? "on" : "off")
silent echo "RELATIVENUMBER=" . (&relativenumber ? "on" : "off")
silent echo "IGNORECASE=" . (&ignorecase ? "on" : "off")
silent echo "UPDATETIME=" . &updatetime
silent echo "TIMEOUTLEN=" . &timeoutlen
silent echo "CLIPBOARD=" . &clipboard
silent echo "INCCOMMAND=" . &inccommand
silent echo "SPLITRIGHT=" . (&splitright ? "on" : "off")
silent echo "SPLITBELOW=" . (&splitbelow ? "on" : "off")
silent echo "BREAKINDENT=" . (&breakindent ? "on" : "off")
silent echo "CONFIRM=" . (&confirm ? "on" : "off")
silent echo "COMPLETEOPT=" . &completeopt
silent echo "ESC_MAP=" . (maparg("<Esc>","n") =~# "nohlsearch" ? "mapped" : "missing")
redir END
qall!
PROBE
HOME="$HOME_DIR" nvim --headless -u "$INIT" -c "source $probe" </dev/null >/dev/null 2>&1 ||
  die "nvim exited non-zero loading basic_config.lua"

echo "---- :messages ----"; cat "$msgs"; echo "-------------------"

# 1) No Lua/Vim errors surfaced while sourcing the config.
if grep -nE "E[0-9]{2,}:|Error detected|Unknown function|module '.*' not found|attempt to" "$msgs"; then
  die "basic_config.lua produced errors on load (the guard regressed)"
fi

# 2) The options it sets actually took effect — proves the file really loaded and
#    that no option name silently no-op'd.
grep -q "TABSTOP=2"         "$msgs" || die "expected tabstop=2 (basic_config did not apply)"
grep -q "SHIFTWIDTH=2"      "$msgs" || die "expected shiftwidth=2"
grep -q "EXPANDTAB=on"      "$msgs" || die "expected expandtab on"
grep -q "RELATIVENUMBER=on" "$msgs" || die "expected relativenumber on"
grep -q "IGNORECASE=on"     "$msgs" || die "expected ignorecase on"
# Editor defaults: each of these is a silent-failure candidate — a typo'd name
# would leave the built-in default in place with no error anywhere.
grep -q "UPDATETIME=250"   "$msgs" || die "expected updatetime=250 (gitsigns blame latency)"
grep -q "TIMEOUTLEN=400"   "$msgs" || die "expected timeoutlen=400"
grep -q "CLIPBOARD=unnamedplus" "$msgs" || die "expected clipboard=unnamedplus"
grep -q "INCCOMMAND=split" "$msgs" || die "expected inccommand=split"
grep -q "SPLITRIGHT=on"    "$msgs" || die "expected splitright on"
grep -q "SPLITBELOW=on"    "$msgs" || die "expected splitbelow on"
grep -q "BREAKINDENT=on"   "$msgs" || die "expected breakindent on"
grep -q "CONFIRM=on"       "$msgs" || die "expected confirm on"
grep -q "COMPLETEOPT=menu,menuone,noselect" "$msgs" || die "expected completeopt for the completion menu"
grep -q "ESC_MAP=mapped"   "$msgs" || die "expected <Esc> to clear the search highlight"

# 3) The map counter (lua/kimoto/usage.lua): a map from this config still does
#    what it did and is counted by its desc; a map set from outside is not.
# A copy, so a probe map can be set from a file inside the config.
cp -RL "$REPO/config/nvim" "$XDG_CONFIG_HOME/nvim"
cat >"$XDG_CONFIG_HOME/nvim/lua/probe.lua" <<'LUA'
vim.keymap.set('n', '<Plug>(probe)', function() vim.g.probed = 1 end)
vim.keymap.set('n', 'zp', '<Plug>(probe)', { desc = 'Probe plug' })
vim.keymap.set('n', '<leader>y', '"ay', { desc = 'Probe operator' })
LUA
counted="$HOME_DIR/counted.lua"
cat >"$counted" <<'LUA'
vim.g.mapleader = ' '
require('kimoto.usage')
require('kimoto/keymaps')
require('probe')
vim.keymap.set('n', 'zq', function() end, { desc = 'Set outside the config' })
vim.cmd('new | vnew')
vim.cmd('normal zp')
vim.cmd('vnew')
local before = vim.fn.winnr()
vim.cmd('exe "normal 2\\<C-l>"')
vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'hello world' })
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(' yiw', true, true, true), 'mx', false)
local esc = vim.fn.maparg('<Esc>', 'n', false, true).callback()
local seen = before .. '>' .. vim.fn.winnr() .. ' ' .. (vim.g.probed or 0)
seen = seen .. ' ' .. vim.fn.getreg('a') .. ' ' .. esc
io.open(vim.env.HOME .. '/moved.txt', 'w'):write(seen):close()
LUA
HOME="$HOME_DIR" nvim --headless -u NONE --cmd "set rtp^=$XDG_CONFIG_HOME/nvim" -c "luafile $counted" -c 'qall!' \
  </dev/null >/dev/null 2>&1 || die "nvim exited non-zero with the map counter"
moved=$(cat "$HOME_DIR/moved.txt")
[ "$moved" = "1>3 1 hello <Cmd>nohlsearch<CR>" ] ||
  die "a counted map no longer does what it did (a count, a <Plug>, an operator, Esc's keys): $moved"
grep -qxF "$(date +%F)	window-focus-right	1" "$XDG_STATE_HOME/nvim-usage/usage.tsv" ||
  die "the press was not counted: $(cat "$XDG_STATE_HOME/nvim-usage/usage.tsv" 2>&1)"
grep -qxF "$(date +%F)	probe-plug	1" "$XDG_STATE_HOME/nvim-usage/usage.tsv" || die "the <Plug> map was not counted"
grep -qx "clear-search-highlight" "$XDG_STATE_HOME/nvim-usage/names" || die "names lacks a map never pressed"
! grep -q "outside" "$XDG_STATE_HOME/nvim-usage/names" || die "a map set outside the config was counted"

echo "PASS"
