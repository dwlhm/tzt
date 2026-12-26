#!/bin/sh
# One place for the compiler flags: build.sh <odin command> <package> [flags]
set -e
cd "$(dirname "$0")" || exit
[ -n "$TZT_DEVSHELL" ] || exec nix develop -c ./build.sh "$@"
command=$1 package=$2
shift 2
mkdir -p build
exec odin "$command" "$package" -collection:tzt=packages -collection:term="$TERM_PACKAGES" -vet -strict-style "$@"
