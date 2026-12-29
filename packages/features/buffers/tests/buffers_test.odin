package buffers_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

@(test)
ls_lists_buffers_and_enter_switches :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "ls")
	defer testkit.discard(dir)
	testkit.write(t, dir, "alpha.txt", "alpha\n")
	testkit.write(t, dir, "beta.txt", "beta\n")

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	// Modify initial unnamed buffer.
	testkit.put(&k, "scratch")
	unnamed := k.e.current

	p1 := fmt.tprintf("%s/alpha.txt", dir)
	p2 := fmt.tprintf("%s/beta.txt", dir)
	testkit.open(&k, p1)
	d1 := k.e.current
	testkit.open(&k, p2)
	d2 := k.e.current

	testkit.press(&k, ":ls\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, k.e.current.path, "[buffers]")

	got := testkit.text(&k)
	lines := strings.split_lines(got, context.temp_allocator)
	testing.expect_value(t, len(lines), 4)
	testing.expect_value(t, lines[0], "1  [new] [+]")
	testing.expect_value(t, lines[1], fmt.tprintf("2  %s", p1))
	testing.expect_value(t, lines[2], fmt.tprintf("3  %s", p2))
	testing.expect_value(t, lines[3], "4  [buffers]")

	// Press Enter on line 1 ([new]) -> switches to unnamed buffer without moving down.
	testkit.press(&k, "gg\r")
	testing.expect(t, k.e.current == unnamed)
	testing.expect_value(t, testkit.text(&k), "scratch")

	// Refresh via :buffers and jump to line 3 (beta.txt).
	testkit.press(&k, ":buffers\r")
	testing.expect_value(t, k.e.current.path, "[buffers]")
	testkit.press(&k, "ggjj\r")
	testing.expect(t, k.e.current == d2)
	testing.expect_value(t, testkit.text(&k), "beta\n")

	// Go back to :ls and jump to alpha.txt.
	testkit.press(&k, ":ls\r")
	testkit.press(&k, "ggj\r")
	testing.expect(t, k.e.current == d1)
	testing.expect_value(t, testkit.text(&k), "alpha\n")

	// A key pressed by accident changes nothing, so Esc still closes it.
	testkit.press(&k, ":ls\r")
	got = testkit.text(&k)
	testkit.press(&k, "ggxdd")
	testing.expect_value(t, testkit.text(&k), got)
	testing.expect(t, strings.contains(testkit.row(&k, k.e.display.rows - 2), "[readout]"), testkit.row(&k, k.e.display.rows - 2))
	testkit.press(&k, "\x1b")
	testing.expect(t, k.e.current == d1)
}

@(test)
b_switches_by_index_and_substring_and_fails_loudly :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "switch")
	defer testkit.discard(dir)
	testkit.write(t, dir, "one.txt", "one\n")
	testkit.write(t, dir, "two.txt", "two\n")
	testkit.write(t, dir, "other.txt", "other\n")

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	p1 := fmt.tprintf("%s/one.txt", dir)
	p2 := fmt.tprintf("%s/two.txt", dir)
	p3 := fmt.tprintf("%s/other.txt", dir)
	testkit.open(&k, p1)
	testkit.open(&k, p2)
	testkit.open(&k, p3)

	// By 1-based index (doc 1 is [new], doc 2 is one.txt).
	testkit.press(&k, ":b 2\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, k.e.current.path, p1)

	// By unique substring using :buffer alias.
	testkit.press(&k, ":buffer two\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, k.e.current.path, p2)

	// Out-of-range index fails loudly.
	testkit.press(&k, ":b 99\r")
	testing.expect(t, k.e.message.error)
	testing.expect_value(t, k.e.current.path, p2)

	testkit.press(&k, ":b 0\r")
	testing.expect(t, k.e.message.error)

	// Missing substring fails loudly.
	testkit.press(&k, ":b nonexistent\r")
	testing.expect(t, k.e.message.error)
	testing.expect_value(t, k.e.current.path, p2)

	// Ambiguous substring fails loudly ("o" matches one.txt, two.txt, other.txt).
	testkit.press(&k, ":b o\r")
	testing.expect(t, k.e.message.error)
	testing.expect_value(t, k.e.current.path, p2)

	// Empty argument fails loudly.
	testkit.press(&k, ":b\r")
	testing.expect(t, k.e.message.error)
}

@(test)
bd_closes_clean_refuses_modified_forces_and_replaces_last :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "bdelete")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.txt", "aaa\n")
	testkit.write(t, dir, "b.txt", "bbb\n")

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	pa := fmt.tprintf("%s/a.txt", dir)
	pb := fmt.tprintf("%s/b.txt", dir)
	testkit.open(&k, pa)
	da := k.e.current
	testkit.open(&k, pb)
	db := k.e.current
	testing.expect(t, k.e.previous == da)

	// Close clean b.txt -> switches to e.previous (a.txt) and clears e.previous.
	testkit.press(&k, ":bd\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect(t, k.e.current == da)
	testing.expect(t, k.e.previous == nil)
	testing.expect_value(t, len(k.e.documents), 2) // [new] and a.txt
	_ = db

	// Modify a.txt -> :bd refuses.
	testkit.press(&k, "ix\x1b")
	testing.expect(t, editor.modified(k.e.current))
	testkit.press(&k, ":bd\r")
	testing.expect(t, k.e.message.error)
	testing.expect(t, k.e.current == da)
	testing.expect_value(t, len(k.e.documents), 2)

	// :bd! forces closing modified a.txt -> switches to remaining [new].
	testkit.press(&k, ":bd!\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, len(k.e.documents), 1)
	testing.expect_value(t, k.e.current.path, "")

	// Closing the last document via :bdelete creates a fresh empty document.
	testkit.press(&k, "ihello\x1b")
	testkit.press(&k, ":bdelete\r")
	testing.expect(t, k.e.message.error) // modified refused
	testkit.press(&k, ":bdelete!\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, len(k.e.documents), 1)
	testing.expect_value(t, k.e.current.path, "")
	testing.expect(t, !editor.modified(k.e.current))
	testing.expect_value(t, testkit.text(&k), "")
}

@(test)
bd_fixes_previous_when_closing_previous_buffer :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "prev")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.txt", "a\n")
	testkit.write(t, dir, "b.txt", "b\n")

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	pa := fmt.tprintf("%s/a.txt", dir)
	pb := fmt.tprintf("%s/b.txt", dir)
	testkit.open(&k, pa)
	testkit.open(&k, pb)
	testing.expect_value(t, k.e.current.path, pb)
	testing.expect_value(t, k.e.previous.path, pa)

	// Close a.txt while b.txt is current.
	testkit.press(&k, ":bd a.txt\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, k.e.current.path, pb)
	testing.expect(t, k.e.previous == nil)
}
