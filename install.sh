#!/bin/sh
# Link the inner kosu.koplugin directory into KOReader's plugins folder.
# The git root is not a plugin: main.lua lives one level down.
set -eu

root=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
plugin="$root/kosu.koplugin"

if [ ! -f "$plugin/main.lua" ] || [ ! -f "$plugin/_meta.lua" ]; then
    echo "kosu.koplugin is missing main.lua or _meta.lua" >&2
    exit 1
fi

if [ -n "${1:-}" ]; then
    dest=$1
else
    data_dir=${KOREADER_DATA_DIR:-$HOME/.config/koreader}
    dest=${KOREADER_PLUGINS_DIR:-$data_dir/plugins}
fi

mkdir -p "$dest"
target="$dest/kosu.koplugin"

if [ -e "$target" ] && [ ! -L "$target" ]; then
    echo "Refusing to replace existing directory $target" >&2
    echo "Move it aside, or pass a different plugins directory." >&2
    exit 1
fi

ln -sfn "$plugin" "$target"
echo "Linked $plugin -> $target"
echo "Restart KOReader."
