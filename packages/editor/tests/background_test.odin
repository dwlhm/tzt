package editor_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "tzt:buffer"
import "tzt:editor"
import "tzt:rope"
import "tzt:testkit"

@(private = "file")
Heard :: struct {
	loads:   [dynamic]editor.Load,
	reloads: [dynamic]editor.Reload,
	d:       ^editor.Document,
}

@(private = "file")
loaded :: proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document, result: editor.Load, _: string) {
	heard := (^Heard)(data)
	append(&heard.loads, result)
	heard.d = d
}

@(private = "file")
reloaded :: proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document, result: editor.Reload, _: string) {
	heard := (^Heard)(data)
	append(&heard.reloads, result)
	heard.d = d
}

@(private = "file")
expect_loads :: proc(t: ^testing.T, heard: ^Heard, want: ..editor.Load, loc := #caller_location) {
	testing.expect_value(t, len(heard.loads), len(want), loc)
	for result, i in want do if i < len(heard.loads) do testing.expect_value(t, heard.loads[i], result, loc)
	clear(&heard.loads)
}

@(private = "file")
expect_reloads :: proc(t: ^testing.T, heard: ^Heard, want: ..editor.Reload, loc := #caller_location) {
	testing.expect_value(t, len(heard.reloads), len(want), loc)
	for result, i in want do if i < len(heard.reloads) do testing.expect_value(t, heard.reloads[i], result, loc)
	clear(&heard.reloads)
}

@(test)
a_document_is_loaded_behind_the_scenes :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "background-load")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a", "text\n")
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	heard: Heard
	defer delete(heard.loads)
	first := k.e.current
	path := fmt.tprintf("%s/a", dir)

	editor.load_document(&k.e, path, &heard, loaded)
	editor.load_document(&k.e, path, &heard, loaded) // twice at once is one document
	testing.expect(t, !k.e.hold.active, "nothing waits for it")
	testkit.press(&k, "")
	expect_loads(t, &heard, editor.Load.Loaded, editor.Load.Loaded)
	testing.expect_value(t, len(k.e.documents), 2)
	testing.expect_value(t, heard.d, editor.find_document(&k.e, path))
	testing.expect_value(t, heard.d, editor.document_of_id(&k.e, heard.d.id))
	testing.expect_value(t, k.e.current, first)
	testing.expect_value(t, k.e.message.text, "")

	editor.load_document(&k.e, path, &heard, loaded)
	expect_loads(t, &heard, editor.Load.Loaded) // it is open: known at once

	editor.load_document(&k.e, fmt.tprintf("%s/none", dir), &heard, loaded)
	editor.load_document(&k.e, "/dev/null", &heard, loaded)
	testkit.press(&k, "")
	testing.expect_value(t, len(heard.loads), 2)
	testing.expect(t, heard.loads[0] != heard.loads[1])
	testing.expect(t, heard.d == nil)
	clear(&heard.loads)
	testing.expect_value(t, len(k.e.documents), 2)

	// Opened by the person while it loads: still one document.
	testkit.write(t, dir, "b", "text\n")
	editor.load_document(&k.e, fmt.tprintf("%s/b", dir), &heard, loaded)
	testkit.press(&k, fmt.tprintf(":e %s/b\r", dir))
	testing.expect_value(t, len(k.e.documents), 3)
	testing.expect(t, strings.has_suffix(k.e.current.path, "/b"))
	expect_loads(t, &heard, editor.Load.Loaded)
}

@(test)
a_check_leaves_the_text_alone :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "check")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a", "old\n")
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	heard: Heard
	defer delete(heard.reloads)
	testkit.open(&k, fmt.tprintf("%s/a", dir))
	d := k.e.current
	testkit.press(&k, "Amine\x1b")

	editor.check_document(&k.e, d, &heard, reloaded)
	testkit.press(&k, "")
	expect_reloads(t, &heard, editor.Reload.Unchanged)

	// The same text in another file: the document is about that one from now
	// on, so saving is no surprise to anybody.
	testkit.write(t, dir, "a", "old\n")
	stamp := d.source.stamp(d.source_state)
	editor.check_document(&k.e, d, &heard, reloaded)
	testkit.press(&k, "")
	expect_reloads(t, &heard, editor.Reload.Unchanged)
	testing.expect(t, d.source.stamp(d.source_state) != stamp)

	testkit.write(t, dir, "a", "theirs\n")
	editor.check_document(&k.e, d, &heard, reloaded)
	testkit.press(&k, "")
	expect_reloads(t, &heard, editor.Reload.Edited)
	testing.expect_value(t, testkit.text(&k), "oldmine\n")
	testing.expect(t, editor.modified(d))

	// Only the content with that stamp is wanted.
	editor.reload_document(&k.e, d, &heard, reloaded, force = true, stamp = 1)
	testkit.press(&k, "")
	expect_reloads(t, &heard, editor.Reload.Moved_On)
	testing.expect_value(t, testkit.text(&k), "oldmine\n")

	editor.check_document(&k.e, d, &heard, reloaded)
	testkit.press(&k, ":w!\r")
	testing.expect_value(t, testkit.content(dir, "a"), "oldmine\n")
	expect_reloads(t, &heard, editor.Reload.Saved)
}

@(test)
redo_is_kept_as_steps_to_undo :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.press(&k, "ione\x1bAtwo\x1bAthree\x1buu")
	d := k.e.current
	version, state := d.version, d.state
	buffer.keep_redo(&d.buffer)
	testing.expect_value(t, d.version, version)
	testing.expect_value(t, testkit.text(&k), "one")

	seen := strings.builder_make(context.temp_allocator)
	for _ in 0 ..< 10 {
		testkit.press(&k, "u")
		fmt.sbprintf(&seen, "%s ", testkit.text(&k))
	}
	testing.expect(t, strings.contains(strings.to_string(seen), "onetwothree "), strings.to_string(seen))
	text, ok := buffer.text_of(&d.buffer, state)
	testing.expect(t, ok && rope.length(text) == len("one"))
	_, ok = buffer.text_of(&d.buffer, 1 << 60)
	testing.expect(t, !ok)
}

@(test)
a_notice_outlives_keys :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	d := k.e.current
	editor.set_notice(d, "be careful")
	testkit.press(&k, "ix\x1b")
	testing.expect(t, strings.contains(testkit.row(&k, 22), "[be careful]"), testkit.row(&k, 22))
	editor.set_notice(d, "")
	testing.expect(t, !strings.contains(testkit.row(&k, 22), "careful"), testkit.row(&k, 22))
}

@(test)
a_pane_can_be_given_the_focus :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.press(&k, "ia\nb\x1b:sp\rgg")
	lower := k.e.active_pane
	editor.focus_pane(&k.e, k.e.root_pane.first)
	testing.expect_value(t, k.e.active_pane, k.e.root_pane.first)
	testing.expect_value(t, k.e.current.view.cursor, 2)
	editor.focus_pane(&k.e, lower)
	testing.expect_value(t, k.e.current.view.cursor, 0)
}
