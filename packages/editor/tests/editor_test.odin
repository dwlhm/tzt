package editor_tests

// An editor made only of features that tzt does not ship, written against the
// public API. What works here works for anybody's feature.

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:testing"
import "tzt:buffer"
import "tzt:editor"
import "tzt:keys"
import "tzt:rope"
import "tzt:testkit"

@(private = "file")
Memory :: struct {
	gate:    sync.Sema, // a load of "/slow" waits for this
	written: string,
	fails:   bool,
	beside:  bool, // a save writes something else too
}

@(private = "file")
memory: Memory

@(private = "file")
memory_source := editor.Source {
	load = proc(path: string, out: ^editor.Loaded) -> editor.Load_Status {
		if path == "/none" do return .Not_Mine
		if path == "/slow" do sync.wait(&memory.gate)
		out.text = rope.from_bytes(&out.pool, transmute([]u8)string("#hidden text\nsecond"))
		return .Loaded
	},
	save = proc(s: ^editor.Save) -> editor.Save_Status {
		if memory.beside do editor.note_written(s, "/beside")
		if memory.fails {
			s.message = strings.clone("the disk said no")
			return .Failed
		}
		if s.agreed == "" {
			s.plan = strings.clone("write it")
			return .Needs_Consent
		}
		memory.written = string(rope.read(s.text, 0, make([]u8, rope.length(s.text))))
		return .Saved
	},
	forget = proc(state: rawptr) {},
	margin = proc(line: []u8) -> int {
		return 0
	},
}

@(private = "file")
start :: proc(e: ^editor.Editor) {
	editor.init(e)
	append(&e.sources, memory_source)
	e.gutter = {width = proc(_: ^rope.Node) -> int {return 2}, label = proc(_: ^editor.Editor, _, _: int, _: []u8) -> string {return "|"}}
	e.status = proc(e: ^editor.Editor, s: ^editor.Status) {editor.status_add(s, .Left, {}, "my %s", "status")}
	e.keyboard.press = proc(e: ^editor.Editor, _: rawptr, key: keys.Key) {
		if key.name != .Char do return
		text := [1]u8{u8(key.char)}
		at := e.current.view.cursor
		editor.insert(e, at, at, string(text[:]))
	}
	editor.add_command(e, "shout", {description = "say it louder", run = proc(e: ^editor.Editor, _: rawptr, what: string, _: bool) {editor.say(e, "%s!", what)}})
	editor.set_size(e, 8, 30)
}

@(private = "file")
type :: proc(e: ^editor.Editor, text: string) {
	for r in text do editor.press(e, {char = r})
}

@(private = "file")
wait :: proc(e: ^editor.Editor) {
	for e.jobs.running > 0 do editor.collect(e, wait = true)
}

@(private = "file")
row :: proc(e: ^editor.Editor, row: int) -> string {
	editor.draw(e)
	b := strings.builder_make(context.temp_allocator)
	for &cell in e.display.next[row * e.display.columns:(row + 1) * e.display.columns] do strings.write_bytes(&b, cell.text[:cell.size])
	return strings.trim_right_space(strings.to_string(b))
}

@(test)
foreign_features_are_enough :: proc(t: ^testing.T) {
	e: editor.Editor
	start(&e)
	defer editor.destroy(&e)
	memory = {}

	editor.open(&e, "/a")
	wait(&e)
	testing.expect_value(t, row(&e, 0), "| #hidden text")
	testing.expect_value(t, row(&e, 6), "my status")
	editor.run(&e, "shout", "hey")
	testing.expect_value(t, row(&e, 7), "hey!")
	testing.expect(t, !editor.run(&e, "nothing"))

	type(&e, "ab")
	editor.save(&e)
	wait(&e)
	testing.expect(t, e.consent.active)
	testing.expect_value(t, row(&e, 0), "write it")
	type(&e, "y")
	wait(&e)
	testing.expect_value(t, memory.written, "ab#hidden text\nsecond")
	delete(memory.written)
	testing.expect(t, !editor.modified(e.current))

	type(&e, "c")
	memory.fails = true
	editor.save(&e, quit = true)
	wait(&e)
	testing.expect(t, e.message.error && !e.quit && editor.modified(e.current), "a failed save must not quit")
	editor.quit(&e, false)
	testing.expect(t, !e.quit)
	editor.quit(&e, true)
	testing.expect(t, e.quit)
}

// Leaving while something is still being written could cut it short.
@(test)
quitting_waits_for_a_save :: proc(t: ^testing.T) {
	e: editor.Editor
	start(&e)
	defer editor.destroy(&e)
	d := e.current
	d.saving = true
	editor.quit(&e, true)
	testing.expect(t, !e.quit && d.then_quit)
	editor.quit(&e, false)
	testing.expect(t, !e.quit)
	editor.quit(&e, true)
	testing.expect(t, e.quit, "asking twice by force leaves a disk that hangs")
	d.saving = false
}

@(test)
a_wait_can_be_given_up :: proc(t: ^testing.T) {
	e: editor.Editor
	start(&e)
	defer editor.destroy(&e)
	memory = {}

	editor.open(&e, "/slow")
	type(&e, "xyz")
	testing.expect_value(t, rope.length(e.current.text), 0)
	testing.expect(t, strings.has_prefix(row(&e, 7), "Opening"), "the screen still answers")
	editor.press(&e, {name = .Escape})
	type(&e, "q") // goes to the text that is still here
	testing.expect_value(t, rope.length(e.current.text), 1)
	testing.expect_value(t, e.current.path, "")

	editor.open(&e, "/fast") // the stuck one does not hold this up
	for e.current.path == "" do editor.collect(&e, wait = true)
	testing.expect_value(t, e.current.path, "/fast")
	sync.post(&memory.gate)
	wait(&e)
	testing.expect_value(t, e.current.path, "/fast")

	editor.open(&e, "/none")
	wait(&e)
	testing.expect(t, e.message.error)
}

@(test)
tiny_and_changing_sizes :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.put(&k, "\tfirst 漢字 line that wraps around\n\x01\xff👨‍👩‍👧\n\nlast")
	for rows in 1 ..= 9 do for columns in 1 ..= 23 {
		editor.set_size(&k.e, rows, columns)
		testkit.press(&k, "Gkjgg\x04\x15v$\x1b")
		editor.draw(&k.e)
		c := k.e.display.cursor
		testing.expect(t, c.row >= 0 && c.row < k.e.display.rows && c.column >= 0 && c.column < k.e.display.columns)
	}
}

@(private = "file")
Counter :: struct {
	inner: mem.Allocator,
	count: int,
}

// Once everything has been used, a key costs no memory from the system.
@(test)
a_warm_key_does_not_allocate :: proc(t: ^testing.T) {
	counter := Counter{inner = context.allocator}
	context.allocator = {
		data = &counter,
		procedure = proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
			c := (^Counter)(data)
			if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed do c.count += 1
			return c.inner.procedure(c.inner.data, mode, size, alignment, old, old_size, loc)
		},
	}
	k: testkit.Kit
	testkit.start(&k, 50, 160)
	defer testkit.stop(&k)
	testkit.put(&k, strings.repeat("\tvalue := call(argument, 10) // comment\n", 5000, context.temp_allocator))
	d := k.e.current
	testing.expect(t, editor.set_notes(d, "note", d.version, {{0, "one", {}}, {20, "two", {}}, {300, "three", {}}}))
	round :: proc(k: ^testkit.Kit) {
		for _ in 0 ..< 200 {
			testkit.send(k, "j")
			editor.draw(&k.e)
			testkit.send(k, "w")
			editor.draw(&k.e)
		}
		testkit.send(k, "gg")
	}
	round(&k)
	before := counter.count
	round(&k)
	testing.expect_value(t, counter.count - before, 0)
}

@(private = "file")
noop_submit :: proc(e: ^editor.Editor, _: rawptr, _: string) {
}

@(test)
prompt_history_is_per_label :: proc(t: ^testing.T) {
	e: editor.Editor
	start(&e)
	defer editor.destroy(&e)

	editor.ask(&e, ":", nil, noop_submit)
	editor.press(&e, {name = .Char, char = 'a'})
	editor.press(&e, {name = .Enter})
	editor.ask(&e, "/", nil, noop_submit)
	editor.press(&e, {name = .Char, char = 'b'})
	editor.press(&e, {name = .Enter})

	h, ok := e.prompt.history[":"]
	testing.expect(t, ok)
	testing.expect_value(t, len(h.entries), 1)
	testing.expect_value(t, h.entries[0], "a")
	h, ok = e.prompt.history["/"]
	testing.expect(t, ok)
	testing.expect_value(t, len(h.entries), 1)
	testing.expect_value(t, h.entries[0], "b")

	// Up on the ":" label recalls only ":" entries.
	editor.ask(&e, ":", nil, noop_submit)
	editor.press(&e, {name = .Up})
	testing.expect_value(t, string(e.prompt.text[:]), "a")
	// Up on the "/" label recalls only "/" entries.
	editor.ask(&e, "/", nil, noop_submit)
	editor.press(&e, {name = .Up})
	testing.expect_value(t, string(e.prompt.text[:]), "b")
}

@(test)
prompt_history_deduplicates_consecutive :: proc(t: ^testing.T) {
	e: editor.Editor
	start(&e)
	defer editor.destroy(&e)

	for _ in 0 ..< 2 {
		editor.ask(&e, ":", nil, noop_submit)
		editor.press(&e, {name = .Char, char = 'a'})
		editor.press(&e, {name = .Enter})
	}
	h, ok := e.prompt.history[":"]
	testing.expect(t, ok)
	testing.expect_value(t, len(h.entries), 1)
}

@(test)
prompt_history_down_restores_draft :: proc(t: ^testing.T) {
	e: editor.Editor
	start(&e)
	defer editor.destroy(&e)

	editor.ask(&e, ":", nil, noop_submit)
	editor.press(&e, {name = .Char, char = 'x'})
	editor.press(&e, {name = .Enter})
	editor.ask(&e, ":", nil, noop_submit)
	editor.press(&e, {name = .Char, char = 'd'})
	editor.press(&e, {name = .Up})
	testing.expect_value(t, string(e.prompt.text[:]), "x")
	editor.press(&e, {name = .Down})
	testing.expect_value(t, string(e.prompt.text[:]), "d")
}

@(test)
prompt_history_without_entries :: proc(t: ^testing.T) {
	e: editor.Editor
	start(&e)
	defer editor.destroy(&e)

	editor.ask(&e, ":", nil, noop_submit)
	editor.press(&e, {name = .Up})
	testing.expect_value(t, string(e.prompt.text[:]), "")
	editor.press(&e, {name = .Down})
	testing.expect_value(t, string(e.prompt.text[:]), "")
}

@(test)
spans_version_merge_and_render :: proc(t: ^testing.T) {
	e: editor.Editor
	start(&e)
	defer editor.destroy(&e)

	d := e.current
	editor.insert(&e, 0, 0, "if x\x011\n")
	v := d.version

	// Stale version is rejected.
	testing.expect(t, !editor.set_spans(d, "syntax", v - 1, {{0, 2, e.theme.keyword}}))
	testing.expect_value(t, len(d.layers), 0)

	// Valid spans on two layers merge properly (non-zero fg/bg override, attrs union).
	testing.expect(t, editor.set_spans(d, "syntax", v, {
		{0, 2, {fg = 6, attrs = {.Bold}}}, // "if"
		{5, 6, {fg = 209}},                // "1"
	}))
	testing.expect(t, editor.set_spans(d, "diag", v, {
		{1, 5, {bg = 53, attrs = {.Underline}}}, // "f x\x01"
	}))
	// Selection on byte 0 ("i") merges theme.selection on top.
	d.view.selection = {0, 1}
	e.theme.selection = {attrs = {.Reverse}}

	editor.draw(&e)
	cols := e.display.columns
	// Gutter width is 2, so text starts at column 2.
	cell_i := e.display.next[0 * cols + 2]
	cell_f := e.display.next[0 * cols + 3]
	cell_sp := e.display.next[0 * cols + 4]
	cell_x := e.display.next[0 * cols + 5]
	cell_esc := e.display.next[0 * cols + 6] // '\x01' renders as "^A" (2 cells) with .Dim
	cell_1 := e.display.next[0 * cols + 8]

	testing.expect_value(t, cell_i.style, editor.Style{fg = 6, bg = 0, attrs = {.Bold, .Reverse}})
	testing.expect_value(t, cell_f.style, editor.Style{fg = 6, bg = 53, attrs = {.Bold, .Underline}})
	testing.expect_value(t, cell_sp.style, editor.Style{fg = 0, bg = 53, attrs = {.Underline}})
	testing.expect_value(t, cell_x.style, editor.Style{fg = 0, bg = 53, attrs = {.Underline}})
	testing.expect_value(t, cell_esc.style, editor.Style{fg = 0, bg = 53, attrs = {.Dim, .Underline}})
	testing.expect_value(t, cell_1.style, editor.Style{fg = 209, bg = 0, attrs = {}})

	// Replacing a layer reuses it without duplicating layer names.
	testing.expect(t, editor.set_spans(d, "syntax", v, {{0, 2, {fg = 3}}}))
	testing.expect_value(t, len(d.layers), 2)

	// Editing bumps d.version, making old spans inactive until replaced or cleared.
	d.view.selection = {}
	editor.insert(&e, 0, 0, " ")
	testing.expect(t, d.version != v)
	editor.draw(&e)
	testing.expect_value(t, e.display.next[0 * cols + 3].style, editor.Style{})

	editor.clear_spans(d, "syntax")
	editor.clear_spans(d, "diag")
	testing.expect_value(t, len(d.layers), 0)
}

@(test)
notes_version_render_and_clip :: proc(t: ^testing.T) {
	e: editor.Editor
	start(&e)
	defer editor.destroy(&e)

	// 30 columns, 2 of them gutter: the third line wraps after 28.
	d := e.current
	editor.insert(&e, 0, 0, "ab\n\n0123456789012345678901234567XY\nend")
	v := d.version
	style := editor.Style{fg = 3, attrs = {.Italic}}

	testing.expect(t, !editor.set_notes(d, "n", v - 1, {{0, "old", style}}), "stale notes are rejected")
	testing.expect(t, !editor.set_notes(nil, "n", v, {}))
	testing.expect_value(t, len(d.notes), 0)

	// The kernel keeps its own copy of the text.
	text := [?]u8{'h', 'e', 'y'}
	testing.expect(t, editor.set_notes(d, "n", v, {{0, string(text[:]), style}, {1, "empty line", style}, {2, "wrapped", style}, {99, "nowhere", style}}))
	text = 'x'
	testing.expect_value(t, row(&e, 0), "| ab  hey")
	testing.expect_value(t, e.display.next[6].style, style)
	testing.expect_value(t, e.display.next[5].style, editor.Style{})
	testing.expect_value(t, row(&e, 1), "|   empty line")
	testing.expect_value(t, row(&e, 2), "| 0123456789012345678901234567")
	testing.expect_value(t, row(&e, 3), "  XY  wrapped")
	testing.expect_value(t, row(&e, 4), "| end")

	// A second layer follows the first.
	testing.expect(t, editor.set_notes(d, "m", v, {{0, "you", {}}}))
	testing.expect_value(t, row(&e, 0), "| ab  hey  you")
	editor.clear_notes(d, "m")

	// Replacing keeps one layer. Text ends at the edge, and a wide character
	// that would cross it is left out.
	testing.expect(t, editor.set_notes(d, "n", v, {{0, "012345678901234567890123456789", style}, {1, "0123456789012345678901234漢z", style}}))
	testing.expect_value(t, len(d.notes), 1)
	testing.expect_value(t, row(&e, 0), "| ab  012345678901234567890123")
	testing.expect_value(t, row(&e, 1), "|   0123456789012345678901234")

	// In a split the edge is the pane's, not the screen's.
	editor.split(&e, vertical = true)
	first := e.root_pane.first.pane.rect
	digits := "0123456789"
	want := fmt.tprintf("| ab  %s│", digits[:first.cols - 6])
	testing.expectf(t, strings.has_prefix(row(&e, 0), want), "%q should start with %q", row(&e, 0), want)
	editor.only_pane(&e)

	// An edit hides notes made for the older text.
	editor.insert(&e, 0, 0, "c")
	testing.expect_value(t, row(&e, 0), "| cab")

	editor.clear_notes(d, "n")
	editor.clear_notes(d, "n")
	testing.expect_value(t, len(d.notes), 0)
	// What is still set when the document goes away is freed with it.
	testing.expect(t, editor.set_notes(d, "left", d.version, {{0, "over", style}}))
}

@(private = "file")
Hook_Log :: struct {
	opens:   int,
	changes: int,
	saves:   int,
	closes:  int,
	last:    ^editor.Document,
}

@(test)
document_lifecycle_hooks :: proc(t: ^testing.T) {
	e: editor.Editor
	start(&e)
	defer editor.destroy(&e)
	memory = {}

	log: Hook_Log
	editor.add_hook(&e, {
		on_open   = proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) { l := (^Hook_Log)(data); l.opens += 1; l.last = d },
		on_change = proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) { l := (^Hook_Log)(data); l.changes += 1; l.last = d },
		on_save   = proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) { l := (^Hook_Log)(data); l.saves += 1; l.last = d },
		on_close  = proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) { l := (^Hook_Log)(data); l.closes += 1; l.last = d },
		data      = &log,
	})

	// Open fires on_open once, without on_change.
	editor.open(&e, "/a")
	wait(&e)
	d := e.current
	testing.expect_value(t, log.opens, 1)
	testing.expect_value(t, log.changes, 0)
	testing.expect_value(t, log.last, d)

	// Reload fires on_open without spurious on_change.
	editor.reload(&e, false)
	wait(&e)
	testing.expect_value(t, log.opens, 2)
	testing.expect_value(t, log.changes, 0)

	// Direct edit fires on_change.
	editor.insert(&e, 0, 0, "x")
	testing.expect_value(t, log.changes, 1)

	// Buffer undo followed by settle fires on_change.
	_, undone := buffer.undo(&d.buffer)
	testing.expect(t, undone)
	editor.press(&e, {name = .Left})
	testing.expect_value(t, log.changes, 2)

	// Save fires on_save after .Saved.
	editor.save(&e)
	wait(&e)
	testing.expect(t, e.consent.active)
	type(&e, "y")
	wait(&e)
	delete(memory.written)
	testing.expect_value(t, log.saves, 1)
	testing.expect_value(t, log.last, d)

	// Close fires on_close before document is freed.
	testing.expect(t, editor.close_document(&e, d))
	testing.expect_value(t, log.closes, 1)
	testing.expect_value(t, log.last, d)

	// new_scratch fires on_open for both new and refreshed scratch docs.
	s := editor.new_scratch(&e, "*scratch*", {}, nil, transmute([]u8)string("one"))
	testing.expect_value(t, log.opens, 3)
	testing.expect_value(t, log.last, s)
	editor.new_scratch(&e, "*scratch*", {}, nil, transmute([]u8)string("two"))
	testing.expect_value(t, log.opens, 4)
	testing.expect_value(t, log.changes, 2)
}

@(test)
what_a_save_writes_beside_its_document_is_told :: proc(t: ^testing.T) {
	e: editor.Editor
	start(&e)
	defer editor.destroy(&e)
	memory = {beside = true}
	defer memory = {}
	count := 0
	editor.add_hook(&e, {
		on_write = proc(_: ^editor.Editor, data: rawptr, paths: []string) {
			if len(paths) == 1 && paths[0] == "/beside" do (^int)(data)^ += 1
		},
		data = &count,
	})
	editor.open(&e, "/a")
	wait(&e)
	editor.save(&e)
	wait(&e)
	testing.expect_value(t, count, 1)
	type(&e, "y")
	wait(&e)
	delete(memory.written)
	testing.expect_value(t, count, 2)
	memory.fails = true // half way
	editor.save(&e)
	wait(&e)
	testing.expect_value(t, count, 3)
	memory.beside = false
	editor.save(&e)
	wait(&e)
	testing.expect_value(t, count, 3)
}

@(test)
text_marked_as_modified_stays_so_until_it_is_saved :: proc(t: ^testing.T) {
	e: editor.Editor
	start(&e)
	defer editor.destroy(&e)
	memory = {}
	editor.open(&e, "/a")
	wait(&e)
	d := e.current
	editor.mark_modified(d)
	type(&e, "x")
	buffer.undo(&d.buffer)
	testing.expect(t, editor.modified(d))
	editor.quit(&e, false)
	testing.expect(t, !e.quit)
	editor.save(&e)
	wait(&e)
	type(&e, "y")
	wait(&e)
	delete(memory.written)
	testing.expect(t, !editor.modified(d))
}

@(test)
view_hook_sees_what_each_pane_draws :: proc(t: ^testing.T) {
	View_Log :: struct {
		tops:  [4]int,
		count: int,
	}
	e: editor.Editor
	start(&e)
	defer editor.destroy(&e)
	editor.insert(&e, 0, 0, strings.repeat("line\n", 1000, context.temp_allocator))
	d := e.current
	editor.move(d, 0)

	log: View_Log
	editor.add_hook(&e, {}) // without on_view
	editor.add_hook(&e, {
		on_view = proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) {
			l := (^View_Log)(data)
			if l.count < len(l.tops) do l.tops[l.count] = d.view.top
			l.count += 1
			d.view = {} // must not reach the pane
		},
		data = &log,
	})
	editor.draw(&e)
	testing.expect_value(t, log.count, 1)
	testing.expect_value(t, log.tops[0], 0)

	// After a jump the hook sees where the view went, not where it was.
	log = {}
	editor.move(d, rope.length(d.text))
	editor.draw(&e)
	testing.expect_value(t, log.count, 1)
	testing.expect(t, log.tops[0] > 0)
	testing.expect_value(t, d.view.top, log.tops[0])
	testing.expect_value(t, d.view.cursor, rope.length(d.text))

	// Two panes on one document: each is announced with its own view.
	editor.split(&e, vertical = true)
	editor.move(d, 0)
	log = {}
	editor.draw(&e)
	testing.expect_value(t, log.count, 2)
	testing.expect(t, log.tops[0] > 0, "the pane left behind stays at the end")
	testing.expect_value(t, log.tops[1], 0)
	testing.expect_value(t, d.view.top, 0)
}

@(test)
uri_source_parent_and_follow_line :: proc(t: ^testing.T) {
	e: editor.Editor
	start(&e)
	defer editor.destroy(&e)

	uri_source := editor.Source {
		load = proc(path: string, out: ^editor.Loaded) -> editor.Load_Status {
			if !strings.has_prefix(path, "virt://") do return .Not_Mine
			out.text = rope.from_bytes(&out.pool, transmute([]u8)string("alpha\nbeta\ngamma"))
			return .Loaded
		},
		forget = proc(_: rawptr) {},
		follow = proc(_: rawptr, doc_path, _: string, line_number: int) -> editor.Follow_Target {
			if doc_path == "virt://child" && line_number == 2 {
				return {path = "virt://leaf", line = 1}
			}
			return {}
		},
		parent = proc(_: rawptr, doc_path: string) -> string {
			if doc_path == "virt://leaf" do return "virt://child"
			if doc_path == "virt://child" do return "virt://root"
			return ""
		},
	}
	inject_at(&e.sources, 0, uri_source)

	editor.open(&e, "virt://child")
	wait(&e)
	testing.expect_value(t, e.current.path, "virt://child")

	// Move to line 2 ("gamma") and follow -> opens virt://leaf at line 1.
	editor.move(e.current, rope.line_start(e.current.text, 2))
	testing.expect(t, editor.follow(&e))
	wait(&e)
	testing.expect_value(t, e.current.path, "virt://leaf")
	testing.expect_value(t, rope.line_of(e.current.text, e.current.view.cursor), 1)

	// open_parent follows Source.parent chain.
	editor.open_parent(&e)
	wait(&e)
	testing.expect_value(t, e.current.path, "virt://child")
	editor.open_parent(&e)
	wait(&e)
	testing.expect_value(t, e.current.path, "virt://root")
}

@(test)
a_place_is_found_as_near_as_there_is_text :: proc(t: ^testing.T) {
	e: editor.Editor
	start(&e)
	defer editor.destroy(&e)
	inject_at(&e.sources, 0, editor.Source {
		load = proc(path: string, out: ^editor.Loaded) -> editor.Load_Status {
			if !strings.has_prefix(path, "virt://") do return .Not_Mine
			out.text = rope.from_bytes(&out.pool, transmute([]u8)string("aé👩\u200d🚀b\n#hid\nlast"))
			return .Loaded
		},
		forget = proc(_: rawptr) {},
		margin = proc(line: []u8) -> int {
			return 1 if len(line) > 0 && line[0] == '#' else 0
		},
		follow = proc(_: rawptr, _, _: string, _: int) -> editor.Follow_Target {
			return {path = "virt://followed", line = 0, column = 14}
		},
	})
	Case :: struct {
		line:   int,
		column: Maybe(int),
		at:     int,
	}
	cases := []Case {
		{0, nil, 0}, {0, 0, 0}, {0, 1, 1}, {0, 14, 14},
		{0, 2, 1}, {0, 9, 3}, // inside é, and inside the astronaut
		{0, 15, 15}, {0, 999, 15}, {0, max(int), 15}, {0, -1, 0},
		{1, nil, 17}, {1, 0, 17}, {1, 3, 19}, // what is hidden is no place
		{9, 2, 23}, {9, 999, 25},
	}
	for c, i in cases {
		// Once while it is opened, and once when it is open.
		path := fmt.tprintf("virt://%d", i)
		for _ in 0 ..< 2 {
			editor.open_at(&e, path, c.line, c.column)
			wait(&e)
			testing.expect_value(t, e.current.path, path)
			testing.expectf(t, e.current.view.cursor == c.at, "%v: at %d", c, e.current.view.cursor)
			editor.move(e.current, 21)
		}
		editor.open_at(&e, path, -1, 3)
		testing.expect_value(t, e.current.view.cursor, 21)
	}
	testing.expect(t, editor.follow(&e))
	wait(&e)
	testing.expect_value(t, e.current.path, "virt://followed")
	testing.expect_value(t, e.current.view.cursor, 14)
}

@(test)
the_name_of_a_scratch_buffer_is_no_file :: proc(t: ^testing.T) {
	e: editor.Editor
	start(&e)
	defer editor.destroy(&e)
	d := editor.new_scratch(&e, "[list]", {}, nil, transmute([]u8)string("text"))
	editor.insert(&e, 0, 0, "more ")
	for force in ([]bool{false, true}) {
		editor.save(&e, force = force)
		testing.expect(t, !d.saving && !e.consent.active)
		testing.expect(t, e.message.error)
		testing.expect_value(t, e.message.text, "Cannot save this document")
	}
}

@(test)
new_scratch_refuses_refresh_while_saving :: proc(t: ^testing.T) {
	Scratch_State :: struct {
		id:      int,
		freed:   ^int,
		started: ^sync.Sema,
		release: ^sync.Sema,
	}
	e: editor.Editor
	start(&e)
	defer editor.destroy(&e)

	freed_first := 0
	freed_second := 0
	started: sync.Sema
	release: sync.Sema

	src := editor.Source {
		save = proc(s: ^editor.Save) -> editor.Save_Status {
			st := (^Scratch_State)(s.state)
			sync.post(st.started)
			sync.wait(st.release)
			// State must still be alive while save runs.
			if st.freed^ != 0 do return .Failed
			s.message = strings.clone("saved")
			return .Saved
		},
		forget = proc(raw: rawptr) {
			if raw == nil do return
			st := (^Scratch_State)(raw)
			st.freed^ += 1
			free(st)
		},
	}

	s1 := new_clone(Scratch_State{id = 1, freed = &freed_first, started = &started, release = &release})
	d := editor.new_scratch(&e, "[grep]", src, s1, transmute([]u8)string("one"))
	testing.expect(t, d != nil)

	editor.save(&e)
	sync.wait(&started)

	s2 := new_clone(Scratch_State{id = 2, freed = &freed_second, started = &started, release = &release})
	refreshed := editor.new_scratch(&e, "[grep]", src, s2, transmute([]u8)string("two"))
	testing.expect(t, refreshed == nil)
	testing.expect(t, e.message.error)
	testing.expect_value(t, freed_first, 0)
	testing.expect_value(t, freed_second, 1)

	sync.post(&release)
	wait(&e)
	testing.expect(t, !e.message.error, e.message.text)
	testing.expect_value(t, freed_first, 0)
}
