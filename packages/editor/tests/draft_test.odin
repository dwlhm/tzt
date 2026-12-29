package editor_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "tzt:buffer"
import "tzt:editor"
import "tzt:rope"
import "tzt:testkit"

@(private = "file")
HISTORY :: "old\nlines\n"

// Opens a document with HISTORY above a Draft.
@(private = "file")
split :: proc(k: ^testkit.Kit, draft: string) -> ^editor.Document {
	text := strings.concatenate({HISTORY, draft}, context.temp_allocator)
	return editor.new_scratch(&k.e, "part", {}, nil, transmute([]u8)text, draft = len(HISTORY))
}

@(test)
a_person_edits_only_the_draft :: proc(t: ^testing.T) {
	Case :: struct {
		start, end: int,
		done:       bool,
	}
	AT :: len(HISTORY)
	for c in ([]Case{
		{0, 0, false},
		{0, 3, false},
		{AT - 1, AT - 1, false},
		{AT - 1, AT + 1, false}, // over the boundary: nothing of it
		{0, AT + 4, false},
		{AT, AT, true}, // right behind it
		{AT, AT + 4, true},
		{AT + 4, AT + 4, true},
	}) {
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		d := split(&k, "mine")
		before := testkit.text(&k)
		done := editor.insert(&k.e, c.start, c.end, "X")
		testing.expectf(t, done == c.done, "%v", c)
		testing.expectf(t, (testkit.text(&k) != before) == c.done, "%v: %q", c, testkit.text(&k))
		testing.expectf(t, k.e.message.error != c.done, "%v: %q", c, k.e.message.text)
		testing.expect_value(t, d.draft, AT)
		testing.expect_value(t, editor.modified(d), c.done)
	}
}

// Of several edits none is made when one is refused.
@(test)
edits_are_refused_together :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	split(&k, "mine")
	x := rope.from_bytes(&k.e.pool, transmute([]u8)string("X"))
	defer rope.release(&k.e.pool, x)
	testing.expect(t, !editor.change_all(&k.e, {{0, 0, x}, {len(HISTORY), len(HISTORY), x}}, 0))
	testing.expect_value(t, testkit.text(&k), HISTORY + "mine")
}

@(test)
the_draft_moves_with_what_a_program_writes :: proc(t: ^testing.T) {
	Case :: struct {
		start, end: int,
		text:       string,
		mine:       string, // the Draft after it
	}
	AT :: len(HISTORY)
	for c in ([]Case{
		{0, 0, "more\n", "mine"},
		{0, 4, "", "mine"},
		{0, AT, "", "mine"},
		{AT, AT, "new ", "new mine"}, // at the boundary it is of the Draft
		{AT + 4, AT + 4, "!", "mine!"},
		{4, AT + 2, "", "ne"},
		{5, AT + 2, "", "lne"}, // mid-line across the boundary: stays at the start of a line
	}) {
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		d := split(&k, "mine")
		node := rope.from_bytes(&k.e.pool, transmute([]u8)c.text)
		editor.change_document(&k.e, d, {{c.start, c.end, node}})
		rope.release(&k.e.pool, node)
		testing.expectf(t, strings.has_suffix(testkit.text(&k), c.mine) && len(testkit.text(&k)) - d.draft == len(c.mine), "%v: %d in %q", c, d.draft, testkit.text(&k))
	}

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	d := split(&k, "mine")
	editor.insert_text(&k.e, d, 4, "said\n")
	testing.expect_value(t, testkit.text(&k)[d.draft:], "mine")
	editor.append_text(&k.e, d, "!", follow = false)
	testing.expect_value(t, testkit.text(&k)[d.draft:], "mine!")

	// Undo does not take back what a program did above.
	testkit.press(&k, "Gx")
	editor.change_document(&k.e, d, {{0, 4, nil}})
	before := testkit.text(&k)
	testkit.press(&k, "uu")
	testing.expect_value(t, testkit.text(&k), before)
	testing.expect_value(t, testkit.text(&k)[d.draft:], "ine!")
}

// What was a Draft and is one no more cannot be undone.
@(test)
undo_stays_in_the_draft :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	d := split(&k, "")
	testing.expect(t, editor.insert(&k.e, d.draft, d.draft, "one\n"))
	editor.set_draft(d, rope.length(d.text))
	_, undone := buffer.undo(&d.buffer)
	testing.expect(t, !undone)
	testing.expect_value(t, testkit.text(&k), HISTORY + "one\n")

	testing.expect(t, editor.insert(&k.e, d.draft, d.draft, "two"))
	_, undone = buffer.undo(&d.buffer)
	testing.expect(t, undone)
	testing.expect_value(t, testkit.text(&k), HISTORY + "one\n")
}

@(test)
a_readout_is_never_unsaved :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	show :: proc(k: ^testkit.Kit, text: string) -> ^editor.Document {
		source := editor.Source{dismissable = true, save = proc(_: ^editor.Save) -> editor.Save_Status {return .Saved}}
		return editor.new_scratch(&k.e, "list", source, nil, transmute([]u8)text, draft = editor.READOUT)
	}
	d := show(&k, "one\n")
	testing.expect(t, !editor.insert(&k.e, 0, 0, "x"))
	testing.expect(t, !editor.insert(&k.e, 4, 4, "x"), "also not at the end")
	show(&k, "two\n")
	editor.append_text(&k.e, d, "three\n", follow = true)
	testing.expect_value(t, testkit.text(&k), "two\nthree\n")
	testing.expect(t, !editor.modified(d))
	_, undone := buffer.undo(&d.buffer)
	testing.expect(t, !undone, "a refresh is no step of the person")
	testkit.press(&k, ":w\r")
	testing.expect(t, strings.contains(k.e.message.text, "no Draft to save"), k.e.message.text)
	testkit.press(&k, "\e")
	testing.expect(t, k.e.current != d, "Esc closes it")
}

// A copy in a file is a file as any other.
@(test)
a_readout_saved_elsewhere_can_be_edited :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "draft-copy")
	defer testkit.discard(dir)
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	editor.new_scratch(&k.e, "list", {}, nil, transmute([]u8)string("one\n"), draft = editor.READOUT)
	testkit.press(&k, fmt.tprintf(":w %s/copy.txt\r", dir))
	testing.expect_value(t, testkit.content(dir, "copy.txt"), "one\n")
	testing.expect_value(t, k.e.current.draft, 0)
	testkit.press(&k, "x")
	testing.expect_value(t, testkit.text(&k), "ne\n")
	testing.expect(t, editor.modified(k.e.current))
}

// The source says anew at each load what can be edited.
@(test)
a_reload_brings_its_draft :: proc(t: ^testing.T) {
	Shelf :: struct {
		draft: int,
	}
	@(static) shelf: Shelf
	shelf = {editor.READOUT}
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	inject_at(&k.e.sources, 0, editor.Source{
		load = proc(path: string, out: ^editor.Loaded) -> editor.Load_Status {
			if !strings.has_prefix(path, "shelf://") do return .Not_Mine
			out.text = rope.from_bytes(&out.pool, transmute([]u8)string("text\n"))
			out.draft = shelf.draft
			return .Loaded
		},
	})
	testkit.open(&k, "shelf://a")
	testing.expect_value(t, k.e.current.draft, editor.READOUT)
	shelf.draft = 0
	testkit.press(&k, ":e!\r")
	testing.expect_value(t, k.e.current.draft, 0)
	shelf.draft = editor.READOUT
	testkit.press(&k, "x:e!\r")
	testing.expect_value(t, k.e.current.draft, editor.READOUT)
	testing.expect_value(t, testkit.text(&k), "text\n")

	// Unchanged text that becomes a Readout forgets undo and redo too.
	shelf.draft = 0
	testkit.press(&k, ":e\r")
	testkit.press(&k, "xu")
	shelf.draft = editor.READOUT
	testkit.press(&k, ":e\r")
	testing.expect_value(t, k.e.current.draft, editor.READOUT)
	testkit.press(&k, "\x12u")
	testing.expect_value(t, testkit.text(&k), "text\n")

	// Refreshing a scratch document with a partial Draft forgets steps above it.
	d := split(&k, "first\n")
	testing.expect(t, editor.insert(&k.e, d.draft, d.draft, "x"))
	split(&k, "second\n")
	_, undone := buffer.undo(&d.buffer)
	testing.expect(t, !undone)
	testing.expect_value(t, testkit.text(&k), HISTORY + "second\n")
}
