package recovery_tests

import "core:fmt"
import "core:testing"
import "tzt:editor"
import "tzt:rope"
import "tzt:testkit"

// begin_loading leaves dir/a on disk with an undo history, and k with a open
// while that history is still being read.
@(private = "file")
begin_loading :: proc(t: ^testing.T, k: ^testkit.Kit, dir: string) {
	path := fmt.tprintf("%s/a", dir)
	testkit.write(t, dir, "a", "one\n")
	testkit.start(k)
	testkit.open(k, path)
	testkit.press(k, "osecret\x1b:w\r")
	testkit.stop(k)
	k^ = {}

	testkit.start(k)
	editor.open(&k.e, path)
	for k.e.current.path != path do editor.collect(&k.e, wait = true)
	testing.expect_value(t, len(k.e.current.undo), 0)
	testing.expect(t, k.e.jobs.running > 0, "the history is still being read")
}

@(test)
a_late_undo_history_goes_to_nobody_else :: proc(t: ^testing.T) {
	reuse: testkit.Reuse
	context.allocator = testkit.reuse_begin(&reuse)
	dir := testkit.scratch(t, "undo-stale")
	defer testkit.discard(dir)
	k: testkit.Kit
	begin_loading(t, &k, dir)
	closed := k.e.current

	reuse.used = 0
	testkit.send(&k, ":bd\r")
	d := editor.new_scratch(&k.e, "[other]", {}, nil, transmute([]u8)string("other text"))
	testing.expect(t, d == closed && reuse.used == 1, "the test needs the same address")
	testkit.press(&k, "")
	testing.expect_value(t, len(d.undo), 0)
	testkit.press(&k, "u")
	testing.expect_value(t, testkit.text(&k), "other text")

	testkit.stop(&k)
	testkit.reuse_end(&reuse)
}

// The same file opened again meanwhile, after its text changed outside, has the
// address and the path of the one that the history was read for.
@(test)
a_late_undo_history_is_not_for_the_same_path_again :: proc(t: ^testing.T) {
	reuse: testkit.Reuse
	context.allocator = testkit.reuse_begin(&reuse)
	dir := testkit.scratch(t, "undo-again")
	defer testkit.discard(dir)
	k: testkit.Kit
	begin_loading(t, &k, dir)
	closed, path := k.e.current, fmt.tprintf("%s/a", dir)

	reuse.used = 0
	testkit.send(&k, ":bd\r")
	d := editor.new_scratch(&k.e, path, {}, nil, transmute([]u8)string("another\n"))
	testing.expect(t, d == closed && reuse.used == 1, "the test needs the same address")
	testkit.press(&k, "")
	testing.expect_value(t, len(d.undo), 0)
	testkit.press(&k, "u")
	testing.expect_value(t, testkit.text(&k), "another\n")

	testkit.stop(&k)
	testkit.reuse_end(&reuse)
}

// Still open under the same id, it gets its history as before.
@(test)
a_late_undo_history_arrives :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "undo-late")
	defer testkit.discard(dir)
	k: testkit.Kit
	begin_loading(t, &k, dir)
	defer testkit.stop(&k)
	d := k.e.current
	editor.new_scratch(&k.e, "[other]", {}, nil, nil) // the focus is elsewhere
	testkit.press(&k, "")
	testing.expect_value(t, len(d.undo), 1)
	editor.show(&k.e, d)
	testkit.press(&k, "u")
	testing.expect_value(t, testkit.text(&k), "one\n")
	testing.expect_value(t, rope.length(d.text), len("one\n"))
}
