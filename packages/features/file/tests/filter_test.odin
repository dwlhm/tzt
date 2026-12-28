package file_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "tzt:testkit"

// The prompt of ! is open while the file changes outside: the lines chosen are
// not where they were.
@(test)
a_filter_does_not_take_other_lines_after_a_reload :: proc(t: ^testing.T) {
	NEW :: "a new and longer top line\nfirst line\nc\nb\na\n"
	dir := testkit.scratch(t, "filter-reload")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a", "first line\nc\nb\na\n")
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.open(&k, fmt.tprintf("%s/a", dir))
	testkit.press(&k, "jVG!")
	testing.expect(t, k.e.prompt.active)
	testkit.write(t, dir, "a", NEW)
	reloaded := testkit.wait_until(&k, proc(k: ^testkit.Kit) -> bool {return strings.has_prefix(testkit.text(k), "a new")})
	testing.expect(t, reloaded, "not reloaded")
	testkit.press(&k, "sort\r")
	testing.expect_value(t, testkit.text(&k), NEW)
	testing.expect(t, k.e.message.error)
}
