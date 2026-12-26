#!/bin/sh
# Everything that must hold before a change is done.
cd "$(dirname "$0")" || exit
[ -n "$TZT_DEVSHELL" ] || exec nix develop -c ./check.sh "$@"
python3 scripts/laws.py &
laws=$!
python3 scripts/laws.py --prove &
prove=$!
./build.sh build src/tzt -o:speed -out:build/tzt &
build=$!
./test.sh
failed=$?
wait $laws || failed=1
wait $prove || failed=1
# Last and alone: it measures time.
wait $build && python3 scripts/e2e.py build/tzt || failed=1
exit $failed
