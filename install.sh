#!/bin/sh
# Installs the latest release of tzt, or updates to it:
#
#   curl -fsSL https://raw.githubusercontent.com/dwlhm/tzt/main/install.sh | sh
#
# A version can be named, also an older one or a prerelease: ... | sh -s -- v0.1.0
# TZT_DIR is the directory to install to, ~/.local/bin when it is not set.
set -eu

RELEASES=https://github.com/dwlhm/tzt/releases

fail() {
	echo "tzt: $1" >&2
	exit 1
}

fetch() {
	curl -fsSL --proto '=https' --retry 2 "$@"
}

# All of it is a function, so that half a download does nothing.
main() {
	[ $# -le 1 ] || fail "usage: install.sh [version]"
	[ "$(uname -s)" = Darwin ] && [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ] ||
		fail "it is only built for Macs with Apple silicon so far"
	system=$(sw_vers -productVersion)
	[ "${system%%.*}" -ge 14 ] || fail "it needs macOS 14 or later, this is $system"
	dir=${TZT_DIR:-$HOME/.local/bin}

	version=${1:-}
	if [ -z "$version" ]; then
		# GitHub leads from there to the page of the newest one, prereleases aside.
		page=$(fetch -I -o /dev/null -w '%{url_effective}' "$RELEASES/latest") || fail "GitHub cannot be reached"
		case $page in
		*/releases/tag/*) version=${page##*/} ;;
		*) fail "there is no release yet, only prereleases may be: name one of $RELEASES" ;;
		esac
	fi
	printf '%s\n' "$version" | grep -Eqx 'v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?' ||
		fail "\"$version\" is no version such as v0.1.0"

	before=
	[ ! -x "$dir/tzt" ] || before=$("$dir/tzt" --version 2>/dev/null </dev/null) || before="another tzt"
	if [ "$before" = "tzt $version" ]; then
		echo "$before is already in $dir"
		return
	fi

	name=tzt-$version-macos-arm64
	work=$(mktemp -d)
	new=
	trap 'rm -rf "$work" ${new:+"$new"}' EXIT
	trap 'exit 1' HUP INT TERM
	echo "Downloading tzt $version"
	fetch -o "$work/$name.tar.gz" "$RELEASES/download/$version/$name.tar.gz" || fail "$version cannot be downloaded, see $RELEASES"
	fetch -o "$work/SHA256SUMS.txt" "$RELEASES/download/$version/SHA256SUMS.txt" || fail "the checksum of $version cannot be downloaded"
	want=$(awk -v file="$name.tar.gz" '$2 == file {print $1}' "$work/SHA256SUMS.txt")
	have=$(shasum -a 256 "$work/$name.tar.gz" | cut -d ' ' -f 1)
	[ -n "$want" ] && [ "$want" = "$have" ] || fail "the download is damaged: its checksum is another one"
	tar -xzf "$work/$name.tar.gz" -C "$work"
	[ "$("$work/$name/tzt" --version </dev/null)" = "tzt $version" ] || fail "the new tzt does not run here"

	mkdir -p "$dir" 2>/dev/null && [ -w "$dir" ] || fail "$dir cannot be written to, name another directory with TZT_DIR"
	# Put in place in one step: a tzt that runs keeps its own file.
	new=$(mktemp "$dir/.tzt-new.XXXXXX")
	cp "$work/$name/tzt" "$new"
	chmod 755 "$new"
	mv -f "$new" "$dir/tzt"
	new=
	echo "tzt $version is in $dir${before:+, it was $before}"

	found=$(command -v tzt || true)
	if [ -z "$found" ]; then
		echo "Your shell does not look there yet. For zsh, and then open a new terminal:"
		echo "  echo 'export PATH=\"$dir:\$PATH\"' >> ~/.zshrc"
	elif [ "$found" != "$dir/tzt" ]; then
		echo "But your shell runs another one first: $found"
	fi
}

main "$@"
