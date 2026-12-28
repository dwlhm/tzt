package ex_tests

import "core:testing"
import "tzt:editor"
import "tzt:testkit"

// The document that a command was started for is closed while it runs, and
// another one gets its address and has the same version.
@(private = "file")
finish_for_another :: proc(t: ^testing.T, command: string) {
	reuse: testkit.Reuse
	context.allocator = testkit.reuse_begin(&reuse)
	k: testkit.Kit
	testkit.start(&k)
	closed := editor.new_scratch(&k.e, "[one]", {}, nil, transmute([]u8)string("first\nsecond\n"))
	testkit.send(&k, command)
	testing.expect(t, k.e.jobs.running > 0, "the command still runs")

	reuse.used = 0
	testkit.send(&k, ":bd\r")
	d := editor.new_scratch(&k.e, "[two]", {}, nil, transmute([]u8)string("other text\nstays\n"))
	testing.expect(t, d == closed && reuse.used == 1, "the test needs the same address")
	testkit.press(&k, "")
	testing.expect_value(t, testkit.text(&k), "other text\nstays\n")
	testing.expect(t, k.e.message.error)

	testkit.stop(&k)
	testkit.reuse_end(&reuse)
}

@(test)
a_late_filter_changes_no_other_document :: proc(t: ^testing.T) {
	finish_for_another(t, "!!printf wrong\r")
}

@(test)
a_late_read_changes_no_other_document :: proc(t: ^testing.T) {
	finish_for_another(t, ":r !printf wrong\r")
}
