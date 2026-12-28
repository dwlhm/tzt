#!/bin/sh
# Runs every package's tests, each as its own process, a few at a time:
# all at once is hardly faster and makes a laptop hot. TZT_TEST_JOBS says how many.
cd "$(dirname "$0")" || exit
[ -n "$TZT_DEVSHELL" ] || exec nix develop -c ./test.sh "$@"
export XDG_CONFIG_HOME=/nonexistent
# For tests that open files without a scratch directory of their own.
export XDG_STATE_HOME="$PWD/build/state"
unset TZT_CONFIG
mkdir -p build
export official="$TERM_PACKAGES/text/segment/tests/data/GraphemeBreakTest.txt"
names=
for dir in packages/*/tests packages/features/*/tests; do
	name=$(echo "$dir" | tr '/' '_')
	names="$names $name"
	# What an earlier run left must not count as the result of this one.
	rm -f "build/$name.exit"
	echo "$dir $name"
done >build/tests.list
xargs -P "${TZT_TEST_JOBS:-2}" -L 1 sh -c '
	./build.sh test "$1" -thread-count:2 -sanitize:address -define:ODIN_TEST_THREADS=1 \
		-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:GRAPHEME_TEST="$official" \
		-out:"build/$2" >"build/$2.log" 2>&1
	echo $? >"build/$2.exit"
' test <build/tests.list
failed=0
for name in $names; do
	if [ "$(cat "build/$name.exit" 2>/dev/null)" = 0 ]; then
		echo "ok    $name: $(grep -ao 'Finished .* tests* in [0-9.a-z]*' "build/$name.log")"
	else
		failed=1
		echo "FAIL  $name"
		grep -avE 'INFO|direnv|GRAPHEME_TEST|show-defineables' "build/$name.log" | head -40
	fi
done
exit $failed
