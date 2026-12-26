#!/bin/sh
# Runs every package's tests, each as its own process, in parallel.
cd "$(dirname "$0")" || exit
[ -n "$TZT_DEVSHELL" ] || exec nix develop -c ./test.sh "$@"
export XDG_CONFIG_HOME=/nonexistent
unset TZT_CONFIG
mkdir -p build
official="$TERM_PACKAGES/text/segment/tests/data/GraphemeBreakTest.txt"
for dir in packages/*/tests packages/features/*/tests; do
	name=$(echo "$dir" | tr '/' '_')
	(
		./build.sh test "$dir" -sanitize:address -define:ODIN_TEST_THREADS=1 \
			-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:GRAPHEME_TEST="$official" \
			-out:"build/$name" >"build/$name.log" 2>&1
		echo $? >"build/$name.exit"
	) &
	names="$names $name"
done
wait
failed=0
for name in $names; do
	if [ "$(cat "build/$name.exit")" = 0 ]; then
		echo "ok    $name: $(grep -ao 'Finished .* tests* in [0-9.a-z]*' "build/$name.log")"
	else
		failed=1
		echo "FAIL  $name"
		grep -avE 'INFO|direnv|GRAPHEME_TEST|show-defineables' "build/$name.log" | head -40
	fi
done
exit $failed
