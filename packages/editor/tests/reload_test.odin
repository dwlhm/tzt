package editor_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import "tzt:editor"
import "tzt:layout"
import "tzt:rope"
import "tzt:testkit"

@(private = "file")
Ended :: struct {
	results: [dynamic]editor.Reload,
	d:       ^editor.Document,
	message: string,
}

@(private = "file")
ended :: proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document, result: editor.Reload, message: string) {
	end := (^Ended)(data)
	append(&end.results, result)
	end.d = d
	end.message = strings.clone(message, context.temp_allocator)
}

@(private = "file")
expect_end :: proc(t: ^testing.T, end: ^Ended, want: ..editor.Reload, loc := #caller_location) {
	testing.expect_value(t, len(end.results), len(want), loc)
	for result, i in want do if i < len(end.results) do testing.expect_value(t, end.results[i], result, loc)
	clear(&end.results)
}

@(private = "file")
numbered :: proc(count: int, prefix := "line") -> string {
	b := strings.builder_make(context.temp_allocator)
	for i in 1 ..= count do fmt.sbprintf(&b, "%s %d\n", prefix, i)
	return strings.to_string(b)
}

@(test)
a_reload_keeps_every_pane_in_place :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "reload-panes")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a", numbered(100))
	testkit.write(t, dir, "b", "other\n")
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	end: Ended
	defer delete(end.results)

	testkit.open(&k, fmt.tprintf("%s/a", dir))
	d := k.e.current
	testkit.press(&k, "50G$zt:split\r80Gzt0lll")
	editor.draw(&k.e)
	upper_top := rope.line_of(d.text, k.e.root_pane.first.pane.view.top)
	lower_top := rope.line_of(d.text, d.view.top)
	testkit.press(&k, ":split\r")
	testkit.open(&k, fmt.tprintf("%s/b", dir)) // the focus is on another document
	other := k.e.current
	old := testkit.content(dir, "a")

	// Lines above change their length, so offsets are of no use.
	testkit.write(t, dir, "a", strings.concatenate({"a longer first line\n", numbered(99, "row")}, context.temp_allocator))
	editor.reload_document(&k.e, d, &end, ended)
	testing.expect(t, !k.e.hold.active, "nothing waits for it")
	testkit.press(&k, "")
	expect_end(t, &end, editor.Reload.Reloaded)
	testing.expect_value(t, end.d, d)
	testing.expect_value(t, k.e.current, other)
	testing.expect(t, !editor.modified(d))
	expect_place :: proc(t: ^testing.T, d: ^editor.Document, view: editor.View, line, column, top: int, loc := #caller_location) {
		testing.expect_value(t, rope.line_of(d.text, view.cursor), line, loc)
		testing.expect_value(t, layout.column({text = d.text, width = 80}, view.cursor), column, loc)
		testing.expect_value(t, rope.line_of(d.text, view.top), top, loc)
	}
	expect_place(t, d, k.e.root_pane.first.pane.view, 49, 6, upper_top)
	expect_place(t, d, d.view, 79, 3, lower_top)
	testing.expect_value(t, testkit.row(&k, 0), " 50 row 49")

	// Undo in the document brings the old text back.
	editor.show(&k.e, d)
	testkit.press(&k, "u")
	testing.expect_value(t, testkit.text(&k), old)
	testing.expect(t, editor.modified(d))
	testkit.press(&k, "\x12")
	testing.expect(t, !editor.modified(d))

	// Fewer lines than the cursors were on.
	testkit.write(t, dir, "a", "only\n")
	editor.reload_document(&k.e, d, &end, ended)
	testkit.press(&k, "")
	expect_end(t, &end, editor.Reload.Reloaded)
	testing.expect_value(t, testkit.text(&k), "only\n")
	testing.expect_value(t, testkit.row(&k, 0), "  1 only")
	testkit.write(t, dir, "a", "")
	editor.reload_document(&k.e, d, &end, ended)
	testkit.press(&k, "")
	expect_end(t, &end, editor.Reload.Reloaded)
	testing.expect_value(t, testkit.text(&k), "")
	editor.draw(&k.e)
}

@(test)
a_reload_that_came_too_late_is_dropped :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "reload-late")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a", "one\ntwo\n")
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	end: Ended
	defer delete(end.results)
	path := fmt.tprintf("%s/a", dir)
	testkit.open(&k, path)
	d := k.e.current

	// The same text outside is no step of the history.
	testkit.write(t, dir, "a", "one\ntwo\n")
	editor.reload_document(&k.e, d, &end, ended)
	testkit.press(&k, "")
	expect_end(t, &end, editor.Reload.Unchanged)
	testkit.press(&k, "u")
	testing.expect_value(t, k.e.message.text, "Nothing to undo")

	testkit.write(t, dir, "a", "outside\n")
	editor.reload_document(&k.e, d, &end, ended)
	testkit.press(&k, "x")
	expect_end(t, &end, editor.Reload.Edited)
	testing.expect_value(t, testkit.text(&k), "ne\ntwo\n")

	// Unsaved changes stay unless force is given.
	editor.reload_document(&k.e, d, &end, ended)
	expect_end(t, &end, editor.Reload.Edited)
	editor.reload_document(&k.e, d, &end, ended, force = true)
	testkit.press(&k, "")
	expect_end(t, &end, editor.Reload.Reloaded)
	testing.expect_value(t, testkit.text(&k), "outside\n")

	// Of two at once the later one counts.
	testkit.write(t, dir, "a", "again\n")
	editor.reload_document(&k.e, d, &end, ended)
	editor.reload_document(&k.e, d, &end, ended)
	testkit.press(&k, "")
	testing.expect_value(t, len(end.results), 2)
	count: [editor.Reload]int
	for result in end.results do count[result] += 1
	testing.expect(t, count[.Superseded] == 1 && count[.Reloaded] == 1)
	clear(&end.results)

	// While it is saved, and after it was.
	testkit.press(&k, "x")
	testkit.send(&k, ":w\r")
	editor.reload_document(&k.e, d, &end, ended, force = true)
	expect_end(t, &end, editor.Reload.Saved)
	testkit.press(&k, "")
	editor.reload_document(&k.e, d, &end, ended)
	testkit.send(&k, ":w\r")
	testkit.press(&k, "")
	expect_end(t, &end, editor.Reload.Saved)
	testing.expect_value(t, testkit.text(&k), "gain\n")

	// Gone, unreadable, never loaded.
	testing.expect(t, os.remove(path) == nil)
	editor.reload_document(&k.e, d, &end, ended)
	testkit.press(&k, "")
	expect_end(t, &end, editor.Reload.Missing)
	testing.expect_value(t, testkit.text(&k), "gain\n")
	testing.expect(t, os.make_directory(path) == nil)
	editor.reload_document(&k.e, d, &end, ended)
	testkit.press(&k, "")
	expect_end(t, &end, editor.Reload.Failed)
	testing.expect(t, end.message != "")
	testing.expect_value(t, testkit.text(&k), "gain\n")

	editor.reload_document(&k.e, d, &end, ended)
	testing.expect(t, editor.close_document(&k.e, d))
	testkit.press(&k, "")
	expect_end(t, &end, editor.Reload.Closed)
	testing.expect_value(t, end.d, nil)
	editor.reload_document(&k.e, k.e.current, &end, ended)
	expect_end(t, &end, editor.Reload.Failed)
}

@(test)
typing_goes_on_after_a_reload :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "reload-typing")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a", "one\ntwo\nthree\n")
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	end: Ended
	defer delete(end.results)
	testkit.open(&k, fmt.tprintf("%s/a", dir))
	testkit.press(&k, "ji")
	testkit.write(t, dir, "a", "ONE!\ntwo\n3\n")
	editor.reload_document(&k.e, k.e.current, &end, ended)
	testkit.press(&k, "")
	testkit.press(&k, "ab\x1b")
	testing.expect_value(t, testkit.text(&k), "ONE!\nabtwo\n3\n")
	testkit.press(&k, "u")
	testing.expect_value(t, testkit.text(&k), "ONE!\ntwo\n3\n")
	testkit.press(&k, "u")
	testing.expect_value(t, testkit.text(&k), "one\ntwo\nthree\n")

	// A selection longer than what is left of the text.
	testkit.press(&k, "\x12GVgg")
	testkit.write(t, dir, "a", "x")
	editor.reload_document(&k.e, k.e.current, &end, ended)
	testkit.press(&k, "")
	editor.draw(&k.e)
	testkit.press(&k, "d")
	testing.expect_value(t, testkit.text(&k), "")
}

@(test)
appended_text_disturbs_nothing :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k, rows = 8)
	defer testkit.stop(&k)
	d := editor.new_scratch(&k.e, "log://x", {}, nil, nil)
	for i in 1 ..= 20 do editor.append_text(&k.e, d, fmt.tprintf("line %d\n", i))
	testkit.press(&k, "")
	testing.expect_value(t, d.view.cursor, 0)
	testing.expect(t, !editor.modified(d))
	testing.expect_value(t, testkit.row(&k, 0), "  1 line 1")
	testing.expect_value(t, len(d.undo), 0)
	testkit.press(&k, "u")
	testing.expect_value(t, k.e.message.text, "Nothing to undo")

	testkit.press(&k, "10Gzt")
	top := testkit.row(&k, 0)
	testing.expect(t, editor.set_spans(d, "s", d.version, {{0, 4, k.e.theme.match}}))
	editor.append_text(&k.e, d, "more\n")
	editor.append_text(&k.e, d, "")
	testing.expect_value(t, d.layers[len(d.layers) - 1].version, d.version)
	testing.expect_value(t, testkit.row(&k, 0), top)
	testing.expect_value(t, rope.line_of(d.text, d.view.cursor), 9)

	// What is typed into it is undone alone.
	testkit.press(&k, "dd")
	editor.append_text(&k.e, d, "last\n")
	testkit.press(&k, "u")
	testing.expect(t, strings.contains(testkit.text(&k), "line 9\nline 10\nline 11\n"))
	testing.expect(t, strings.has_suffix(testkit.text(&k), "line 20\nmore\nlast\n"))
	testing.expect(t, !editor.modified(d))

	// It works for a document that is not in view, and tells on_change once.
	seen := 0
	editor.add_hook(&k.e, {data = &seen, on_change = proc(_: ^editor.Editor, data: rawptr, _: ^editor.Document) {(^int)(data)^ += 1}})
	editor.new_scratch(&k.e, "log://y", {}, nil, nil)
	testkit.press(&k, "l")
	seen = 0
	for _ in 0 ..< 5 do editor.append_text(&k.e, d, "x")
	testkit.press(&k, "l")
	testing.expect_value(t, seen, 1)
}

// An append costs about the same whatever is there already. It is measured
// against a small document, so a busy machine does not matter.
@(test)
appending_costs_what_is_appended :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	measure :: proc(k: ^testkit.Kit, size: int, undo: bool) -> time.Duration {
		start := make([]u8, size)
		defer delete(start)
		for &b, i in start do b = '\n' if i % 64 == 63 else 'x'
		d := editor.new_scratch(&k.e, fmt.tprintf("log://%d-%v", size, undo), {}, nil, start)
		if undo do testkit.press(k, "x")
		ROUNDS :: 5000
		begin := time.tick_now()
		for _ in 0 ..< ROUNDS do editor.append_text(&k.e, d, "a line of output that is as long as many others are, about so\n")
		return time.tick_since(begin) / ROUNDS
	}
	small := measure(&k, 1 << 10, false)
	large := measure(&k, 32 << 20, false)
	undone := measure(&k, 32 << 20, true)
	fmt.printfln("append 63 bytes: %v to 1 KiB, %v to 32 MiB, %v with undo history", small, large, undone)
	testing.expect(t, large < 20 * small)
	testing.expect(t, undone < 40 * small)
}
