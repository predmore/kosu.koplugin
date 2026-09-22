#!/bin/sh
# Build dist/kosu.koplugin.zip for a manual install or a GitHub release.
# The only top-level entry is kosu.koplugin/, which is what Storefront and
# the App Store look for when they unpack an archive.
set -eu

cd "$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"

meta_ver=$(sed -n 's/^[[:space:]]*version = "\([^"]*\)".*/\1/p' kosu.koplugin/_meta.lua)
code_ver=$(sed -n 's/^return "\([^"]*\)".*/\1/p' kosu.koplugin/kosu/version.lua)
if [ -z "$meta_ver" ] || [ "$meta_ver" != "$code_ver" ]; then
    echo "kosu.koplugin/_meta.lua version (${meta_ver:-missing}) does not match kosu/version.lua (${code_ver:-missing})" >&2
    exit 1
fi

if [ ! -f kosu.koplugin/main.lua ]; then
    echo "kosu.koplugin/main.lua is missing" >&2
    exit 1
fi

mkdir -p dist
out="$PWD/dist/kosu.koplugin.zip"
rm -f "$out"
zip -r -X "$out" kosu.koplugin \
    -x '*/.DS_Store' \
    -x '*/.git/*' \
    -x '*.tmp' \
    -x '*.part'
echo "Wrote $out"
