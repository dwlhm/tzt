#!/bin/sh
# Builds what is here and installs it as tzt-dev, beside the tzt of a release.
# The process has that name too: pkill -x tzt-dev ends no other tzt.
# TZT_DIR is the directory to install to, ~/.local/bin when it is not set.
set -e
cd "$(dirname "$0")" || exit
[ -n "$TZT_DEVSHELL" ] || exec nix develop -c ./dev.sh "$@"
dir=${TZT_DIR:-$HOME/.local/bin}
version=dev-$(git rev-parse --short HEAD)
[ -z "$(git status --porcelain)" ] || version=$version-changed
./build.sh build src/tzt -o:speed -define:TZT_VERSION="$version" -out:build/tzt-dev
mkdir -p "$dir"
# In one step: one that runs keeps its own file.
cp build/tzt-dev "$dir/.tzt-dev.new"
mv -f "$dir/.tzt-dev.new" "$dir/tzt-dev"
echo "$("$dir/tzt-dev" --version) is in $dir/tzt-dev"
