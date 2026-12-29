#!/bin/sh
# Makes what a release offers, in build/release: package.sh <version>
# The version is a git tag such as v0.1.0, or dev to try this out.
set -e
cd "$(dirname "$0")/.." || exit
[ -n "$TZT_DEVSHELL" ] || exec nix develop -c scripts/package.sh "$@"
version=$1
if ! printf '%s\n' "$version" | grep -Eqx 'dev|v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?'; then
	echo "usage: package.sh <version>, such as v0.1.0, v0.1.0-rc.1 or dev" >&2
	exit 2
fi
name=tzt-$version-macos-arm64
out=build/release
rm -rf "$out"
mkdir -p "$out/$name"
./build.sh build src/tzt -o:speed -define:TZT_VERSION="$version" -out:"$out/$name/tzt"

# It has to run where there is no Nix.
libraries=$(otool -L "$out/$name/tzt" | tail -n +2)
if printf '%s\n' "$libraries" | grep -Ev '^[[:space:]]*(/usr/lib/|/System/Library/)'; then
	echo "package.sh: tzt needs the libraries above, which only this machine has" >&2
	exit 1
fi
codesign --verify --strict "$out/$name/tzt"
[ "$("$out/$name/tzt" --version)" = "tzt $version" ]

cp LICENSE README.md "$out/$name/"
# The tables for the width and the borders of characters are made from its data.
cp "$TERM_PACKAGES/text/segment/tests/data/license.txt" "$out/$name/LICENSE-UNICODE"
chmod u+w "$out/$name/LICENSE-UNICODE"
tar -czf "$out/$name.tar.gz" -C "$out" "$name"
(cd "$out" && shasum -a 256 "$name.tar.gz" >SHA256SUMS.txt)
cat "$out/SHA256SUMS.txt"
