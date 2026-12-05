#!/bin/bash

# Keeps bat's theme/syntax cache usable across a bat upgrade. bat refuses to
# print anything while $(bat --cache-dir) holds a cache built by another
# version, so after `brew upgrade bat` every `cat` (aliased to bat) fails until
# someone rebuilds or clears it.
#
# Rebuild only when the config dir holds custom themes or syntaxes: without
# them `bat cache --build` writes a copy of the built-in set, which the next
# upgrade breaks again. Otherwise clear any cache, so bat uses its built-in set
# and no upgrade can break it. Run from mkworld.sh and after brew_auto_upgrade.sh.
#
# Exit status: 0 also when bat is missing; non-zero only when bat cache fails.

set -eu

bat_bin="$(command -v bat || command -v batcat || true)"
if [ -z "$bat_bin" ]; then
    echo "bat not found; skipping its cache" >&2
    exit 0
fi

config_dir="$("$bat_bin" --config-dir)"
cache_dir="$("$bat_bin" --cache-dir)"

has_entries() { [ -d "$1" ] && [ -n "$(ls -A "$1")" ]; }

if has_entries "$config_dir/themes" || has_entries "$config_dir/syntaxes"; then
    "$bat_bin" cache --build >/dev/null
    echo "bat: rebuilt its cache for the custom themes/syntaxes in $config_dir"
elif [ -e "$cache_dir/metadata.yaml" ] || [ -e "$cache_dir/themes.bin" ] || [ -e "$cache_dir/syntaxes.bin" ]; then
    "$bat_bin" cache --clear >/dev/null
    echo "bat: cleared a cache no custom theme or syntax needs"
fi
