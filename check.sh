#!/bin/sh
# Everything that must hold before a change is done. One step after the other and
# at low priority, so that the laptop stays usable: only test.sh runs in parallel.
cd "$(dirname "$0")" || exit
[ -n "$TZT_DEVSHELL" ] || exec nix develop -c ./check.sh "$@"
failed=0
nice -n 10 python3 scripts/laws.py || failed=1
nice -n 10 python3 scripts/laws.py --prove || failed=1
nice -n 10 ./test.sh || failed=1
nice -n 10 scripts/test_install.sh || failed=1
# Last and at normal priority: e2e measures time.
nice -n 10 ./build.sh build src/tzt -o:speed -out:build/tzt-dev && python3 scripts/e2e.py build/tzt-dev || failed=1
exit $failed
