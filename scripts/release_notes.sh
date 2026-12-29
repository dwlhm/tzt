#!/bin/sh
# Writes the text of a release: release_notes.sh <tag>
# What is new comes from the subjects of the commits since the tag before.
set -e
cd "$(dirname "$0")/.." || exit
tag=$1
git rev-parse --verify --quiet "refs/tags/$tag" >/dev/null || {
	echo "release_notes.sh: there is no tag \"$tag\"" >&2
	exit 2
}

# section writes the commits of one type, or nothing when there are none.
section() {
	found=$(git log --no-merges --format=%s "$before..$tag" | sed -En "s/^$1(\(([^)]*)\))?!?: /\2: /p" | sed -E 's/^: //; s/^/- /')
	[ -z "$found" ] || printf '## %s\n\n%s\n\n' "$2" "$found"
}

if before=$(git describe --tags --abbrev=0 --match 'v*' "$tag^" 2>/dev/null); then
	section feat New
	section fix Fixed
	section perf Faster
else
	printf 'The first release.\n\n'
fi
cat <<END
## Install

For a Mac with Apple silicon and macOS 14 or later:

\`\`\`sh
curl -fsSL https://raw.githubusercontent.com/dwlhm/tzt/main/install.sh | sh -s -- $tag
\`\`\`

Without the version it takes the latest release. By hand, or to build it:
https://dwlhm.github.io/tzt/guide/install/
END
