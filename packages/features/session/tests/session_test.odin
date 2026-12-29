package session_tests

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "tzt:editor"
import "tzt:features/session"
import "tzt:rope"
import "tzt:testkit"

@(private)
Desk :: struct {
	dir, before: string,
}

// sit makes a directory with files a to d and works in it.
@(private)
sit :: proc(t: ^testing.T, name: string) -> (desk: Desk) {
	desk.dir = testkit.scratch(t, name)
	for file in ([]string{"a", "b", "c", "d"}) {
		b := strings.builder_make(context.temp_allocator)
		for i in 0 ..< 200 do fmt.sbprintf(&b, "%s line %d\n", file, i)
		testkit.write(t, desk.dir, file, strings.to_string(b))
	}
	desk.before, _ = os.get_working_directory(context.temp_allocator)
	posix.chdir(fmt.ctprint(desk.dir))
	return
}

@(private)
rise :: proc(desk: Desk) {
	posix.chdir(fmt.ctprint(desk.before))
	testkit.discard(desk.dir)
}

@(private)
leave :: proc(t: ^testing.T, k: ^testkit.Kit, loc := #caller_location) {
	problem := session.leave(k.features.session)
	testing.expect_value(t, problem, "", loc)
	delete(problem)
	testkit.stop(k)
	k^ = {}
}

// work opens a, b, c in panes and d behind them, and leaves.
@(private)
work :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k, 40, 120)
	testkit.press(&k, ":e d\r:e a\r:51\rlll:vsp b\r:31\r:sp c\r:11\r\x17h")
	k.e.root_pane.ratio = 0.3
	editor.draw(&k.e)
	leave(t, &k)
}

// layout is the panes as text: names with the line and column of the cursor.
@(private)
layout :: proc(k: ^testkit.Kit, node: ^editor.Split_Node) -> string {
	if !node.is_leaf {
		return fmt.tprintf("%s%.1f(%s %s)", "V" if node.axis == .Vertical else "H", node.ratio, layout(k, node.first), layout(k, node.second))
	}
	d, active := node.pane.document, node == k.e.active_pane
	view := d.view if active else node.pane.view
	line := rope.line_of(d.text, view.cursor)
	return fmt.tprintf("%s%s:%d:%d", "*" if active else "", filepath.base(d.path) if d.path != "" else "-", line, view.cursor - rope.line_start(d.text, line))
}

WORK :: "V0.3(*a:50:3 H0.5(b:30:0 c:10:0))"

@(private)
shows :: proc(t: ^testing.T, k: ^testkit.Kit, want: string, loc := #caller_location) {
	testing.expect_value(t, layout(k, k.e.root_pane), want, loc)
}

@(private)
says :: proc(t: ^testing.T, k: ^testkit.Kit, want: string, loc := #caller_location) {
	testing.expectf(t, strings.contains(k.e.message.text, want), "it says %q", k.e.message.text, loc = loc)
}

// saved is the path of the only saved session.
@(private)
saved :: proc(t: ^testing.T, desk: Desk, loc := #caller_location) -> string {
	folder := fmt.tprintf("%s-state/tzt/session", desk.dir)
	names, err := os.read_all_directory_by_path(folder, context.temp_allocator)
	testing.expect(t, err == nil && len(names) == 1, "there is one session", loc = loc)
	return names[0].fullpath if len(names) == 1 else ""
}

@(test)
a_session_comes_back :: proc(t: ^testing.T) {
	desk := sit(t, "session-back")
	defer rise(desk)
	work(t)
	info: posix.stat_t
	testing.expect_value(t, posix.stat(fmt.ctprintf("%s-state/tzt/session", desk.dir), &info), posix.result.OK)
	testing.expect_value(t, info.st_mode & {.IRGRP, .IXGRP, .IROTH, .IXOTH}, posix.mode_t{})

	k: testkit.Kit
	testkit.start(&k, 40, 120)
	testkit.press(&k, ":session\r")
	shows(t, &k, WORK)
	says(t, &k, "Session: 4 files")
	testing.expect(t, !k.e.message.error)
	d := editor.find_document(&k.e, fmt.tprintf("%s/d", desk.dir))
	testing.expect(t, d != nil, "a file that is not in view is open too")
	top := rope.line_of(k.e.current.text, k.e.current.view.top)
	editor.draw(&k.e)
	testing.expect_value(t, rope.line_of(k.e.current.text, k.e.current.view.top), top)

	// Again, on top of other work: nothing is lost by it.
	testkit.press(&k, "x:only\r:e d\rx:session\r")
	shows(t, &k, WORK)
	testing.expect(t, editor.modified(d) && editor.modified(k.e.current))
	testkit.press(&k, ":only\r")
	leave(t, &k)

	// Three files are gone from the screen, not from the session.
	testkit.start(&k, 40, 120)
	testkit.press(&k, ":session\r")
	shows(t, &k, "*a:50:3")
	testing.expect(t, editor.find_document(&k.e, fmt.tprintf("%s/c", desk.dir)) != nil)
	testkit.stop(&k)
}

@(test)
it_comes_by_itself_only_when_wanted :: proc(t: ^testing.T) {
	desk := sit(t, "session-auto")
	defer rise(desk)
	work(t)
	Case :: struct {
		option: string,
		named:  bool,
		want:   string,
	}
	for c in ([?]Case{{"on", false, WORK}, {"on", true, "*-:0:0"}, {"off", false, "*-:0:0"}, {"", false, "*-:0:0"}}) {
		k: testkit.Kit
		testkit.start(&k, 40, 120)
		if c.option != "" do testkit.press(&k, fmt.tprintf(":set session %s\r", c.option))
		testing.expect(t, !k.e.message.error, k.e.message.text)
		k.e.message.text = ""
		session.begin(k.features.session, c.named)
		testkit.press(&k, "")
		shows(t, &k, c.want)
		testing.expect_value(t, k.e.message.text, "")
		testkit.stop(&k)
	}

	// Without a session there is nothing to say about it, unless it is asked for.
	posix.unlink(fmt.ctprint(saved(t, desk)))
	k: testkit.Kit
	testkit.start(&k)
	testkit.press(&k, ":set session on\r")
	session.begin(k.features.session, false)
	testkit.press(&k, "")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testkit.press(&k, ":session\r")
	says(t, &k, "No session is saved for")
	testkit.press(&k, ":set session maybe\r")
	testing.expect(t, k.e.message.error)
	testkit.stop(&k)
}

@(test)
missing_files_are_left_out :: proc(t: ^testing.T) {
	desk := sit(t, "session-missing")
	defer rise(desk)
	work(t)
	k: testkit.Kit
	os.remove("b")
	testkit.start(&k, 40, 120)
	testkit.press(&k, ":session\r")
	shows(t, &k, "V0.3(*a:50:3 c:10:0)")
	testing.expect(t, k.e.message.error)
	says(t, &k, "b is left out: it is gone")
	testkit.stop(&k)
	k = {}

	// One is shorter now, one may not be read.
	testkit.write(t, desk.dir, "a", "ab\n")
	posix.chmod("c", {})
	testkit.start(&k, 40, 120)
	testkit.press(&k, ":session\r")
	shows(t, &k, "*a:0:1")
	says(t, &k, "1 more of 4 are left out")
	testkit.stop(&k)
	k = {}

	for name in ([]string{"a", "c", "d"}) do os.remove(name)
	testkit.start(&k, 40, 120)
	testkit.press(&k, "ikept\x1b:session\r")
	testing.expect_value(t, testkit.text(&k), "kept")
	says(t, &k, "3 more of 4 are left out")
	testkit.stop(&k)
}

@(test)
a_damaged_session_blocks_nothing :: proc(t: ^testing.T) {
	desk := sit(t, "session-damaged")
	defer rise(desk)
	work(t)
	path := saved(t, desk)
	good, _ := os.read_entire_file(path, context.temp_allocator)
	text := string(good)
	swap :: proc(text, a, b: string) -> string {
		changed, _ := strings.replace(text, a, b, 1, context.temp_allocator)
		return changed
	}
	Case :: struct {
		content, says: string,
	}
	for c in ([?]Case {
		{"", "is damaged"},
		{"\x00\xff\n", "is damaged"},
		{text[:len(text) / 2], "is damaged"},
		{text[:len(text) - 1], "is damaged"},
		{swap(text, "file 50", "file 51"), "is damaged"},
		{swap(text, "tzt-session 1", "tzt-session 2"), "from a newer tzt"},
	}) {
		testkit.write(t, "", path[1:], c.content)
		k: testkit.Kit
		testkit.start(&k, 40, 120)
		testkit.press(&k, ":set session on\r")
		session.begin(k.features.session, false)
		testkit.press(&k, "")
		shows(t, &k, "*-:0:0")
		testing.expect(t, k.e.message.error)
		says(t, &k, c.says)
		testkit.press(&k, ":e a\r")
		shows(t, &k, "*a:0:0")

		problem := session.leave(k.features.session)
		defer delete(problem)
		after, _ := os.read_entire_file(path, context.temp_allocator)
		if c.says == "from a newer tzt" {
			testing.expect(t, strings.contains(problem, c.says), problem)
			testing.expect_value(t, string(after), c.content)
		} else {
			testing.expect_value(t, problem, "")
			testing.expect(t, strings.has_prefix(string(after), "tzt-session 1\n"), string(after))
		}
		testkit.stop(&k)
	}
}

@(test)
what_is_worth_keeping :: proc(t: ^testing.T) {
	desk := sit(t, "session-keep")
	defer rise(desk)
	work(t)
	path := saved(t, desk)
	keys_leave :: proc(t: ^testing.T, keys: string, named: bool) {
		k: testkit.Kit
		testkit.start(&k, 40, 120)
		session.begin(k.features.session, named)
		testkit.press(&k, keys)
		leave(t, &k)
	}
	was, _ := os.read_entire_file(path, context.temp_allocator)
	same :: proc(t: ^testing.T, path: string, was: []u8, loc := #caller_location) {
		now, _ := os.read_entire_file(path, context.temp_allocator)
		testing.expect_value(t, string(now), string(was), loc)
	}
	// Nothing open, only what is not a file, or a look at one file.
	keys_leave(t, "itext\x1b", false)
	keys_leave(t, ":e new\rix\x1b", false)
	keys_leave(t, ":e a\r", true)
	keys_leave(t, ":e a\r", false)
	same(t, path, was)

	// A session that was brought back is replaced by whatever is left of it.
	keys_leave(t, ":session\r:only\r:e b\r:bd\r:e c\r:bd\r:e d\r:bd\r", false)
	now := testkit.content("", path[1:])
	testing.expect_value(t, strings.count(now, "\nfile "), 1)
	keys_leave(t, ":e b\r", false)
	now = testkit.content("", path[1:])
	testing.expect(t, strings.contains(now, "/b\n") && !strings.contains(now, "/a\n"), now)
	keys_leave(t, ":e c\r", true)
	now = testkit.content("", path[1:])
	testing.expect(t, strings.contains(now, "/b\n"), now)

	// Another directory has its own.
	os.make_directory("sub")
	testkit.write(t, desk.dir, "sub/x", "x\n")
	posix.chdir("sub")
	k: testkit.Kit
	testkit.start(&k)
	testkit.press(&k, ":session\r")
	says(t, &k, "No session is saved for")
	testkit.stop(&k)
	keys_leave(t, ":e x\r", false)
	posix.chdir("..")
	testing.expect_value(t, testkit.content("", path[1:]), now)
}

@(test)
panes_without_a_file_give_way :: proc(t: ^testing.T) {
	desk := sit(t, "session-panes")
	defer rise(desk)
	k: testkit.Kit
	testkit.start(&k, 40, 120)
	testkit.press(&k, ":e a\r:3\r:vsp\r:9\r:sp\r:ls\r")
	leave(t, &k)
	testkit.start(&k, 40, 120)
	testkit.press(&k, ":session\r")
	// The same file twice, each pane with its own place.
	shows(t, &k, "V0.5(a:2:0 *a:8:0)")
	testkit.press(&k, ":only\r:e b\r:ls\r")
	leave(t, &k)
	testkit.start(&k, 40, 120)
	testkit.press(&k, ":session\r")
	shows(t, &k, "*b:0:0")
	testkit.stop(&k)
}

// The rest of the files comes while the person works. What they do with one of
// those files in the meantime counts.
@(test)
the_person_is_faster :: proc(t: ^testing.T) {
	desk := sit(t, "session-faster")
	defer rise(desk)
	k: testkit.Kit
	testkit.start(&k, 40, 120)
	testkit.press(&k, ":e b\r:e c\r:e d\r:e a\r")
	leave(t, &k)

	Slow :: struct {
		first: bool, // the next load of b waits for gate
		gate:  sync.Sema,
	}
	@(static) slow: Slow
	begin :: proc(k: ^testkit.Kit) {
		slow = {first = true}
		testkit.start(k, 40, 120)
		inject_at(&k.e.sources, 0, editor.Source{load = proc(path: string, _: ^editor.Loaded) -> editor.Load_Status {
			if filepath.base(path) == "b" && sync.atomic_exchange(&slow.first, false) do sync.wait(&slow.gate)
			return .Not_Mine
		}})
		testkit.send(k, ":session\r")
		testkit.wait_until(k, proc(k: ^testkit.Kit) -> bool {return k.e.current.path != "" && !sync.atomic_load(&slow.first)})
	}
	// type sends keys whose files come although b still waits.
	type :: proc(k: ^testkit.Kit, keys: string) {
		testkit.send(k, keys)
		testkit.wait_until(k, proc(k: ^testkit.Kit) -> bool {return !k.e.hold.active})
	}
	names :: proc(k: ^testkit.Kit) -> string {
		b := strings.builder_make(context.temp_allocator)
		for name in ([?]string{"a", "b", "c", "d"}) {
			for d in k.e.documents do if filepath.base(d.path) == name do strings.write_string(&b, name)
		}
		return strings.to_string(b)
	}

	// Closed while it is loaded, and before its turn.
	begin(&k)
	type(&k, ":e b\r")
	type(&k, ":bd\r")
	type(&k, ":e c\r")
	type(&k, ":bd\r")
	testing.expect_value(t, names(&k), "a")
	sync.post(&slow.gate)
	testkit.press(&k, "")
	testing.expect_value(t, names(&k), "ad")
	says(t, &k, "Session: 4 files")
	testkit.stop(&k)

	// Closed and opened again: it stays, where the person is in it.
	k = {}
	begin(&k)
	type(&k, ":e b\r")
	type(&k, ":bd\r")
	type(&k, ":e b\r")
	type(&k, ":7\r")
	sync.post(&slow.gate)
	testkit.press(&k, "")
	testing.expect_value(t, names(&k), "abcd")
	shows(t, &k, "*b:6:0")
	testkit.stop(&k)
}

@(test)
it_can_be_given_up :: proc(t: ^testing.T) {
	desk := sit(t, "session-cancel")
	defer rise(desk)
	work(t)
	path := saved(t, desk)
	was := testkit.content("", path[1:])
	k: testkit.Kit
	testkit.start(&k, 40, 120)
	testkit.send(&k, ":session\r")
	testing.expect(t, k.e.hold.active)

	// Ending now must not save the half of it.
	problem := session.leave(k.features.session)
	testing.expect_value(t, problem, "")
	testkit.send(&k, "\x1b")
	testkit.press(&k, "")
	shows(t, &k, "*-:0:0")
	testing.expect_value(t, len(k.e.documents), 1)
	testing.expect_value(t, k.e.message.text, "Cancelled")
	testing.expect_value(t, testkit.content("", path[1:]), was)

	// Ending, and giving up, while some files are open already.
	testkit.send(&k, ":session\r")
	for k.e.jobs.running > 0 && len(k.e.documents) < 3 do editor.collect(&k.e, wait = true)
	problem = session.leave(k.features.session)
	testing.expect_value(t, problem, "")
	testing.expect_value(t, testkit.content("", path[1:]), was)
	if k.e.hold.active do testkit.send(&k, "\x1b")
	testkit.press(&k, "")
	testkit.press(&k, ":session\r")
	shows(t, &k, WORK)
	testkit.stop(&k)
}

@(test)
two_at_once_do_not_tear_it :: proc(t: ^testing.T) {
	desk := sit(t, "session-two")
	defer rise(desk)
	Writer :: struct {
		k:      testkit.Kit,
		failed: int,
	}
	writers: [2]Writer
	for &w, i in writers {
		testkit.start(&w.k, 40, 120)
		testkit.press(&w.k, ":e a\r:e b\r:sp c\r" if i == 0 else ":e c\r:e d\r")
	}
	run :: proc(w: ^Writer) {
		for i in 0 ..< 40 {
			// Another place each time, or there is nothing new to write.
			editor.move(w.k.e.current, i)
			problem := session.leave(w.k.features.session)
			if problem != "" {
				w.failed += 1
				fmt.eprintln(problem)
			}
			delete(problem)
			free_all(context.temp_allocator)
		}
	}
	threads: [2]^thread.Thread
	for &w, i in writers do threads[i] = thread.create_and_start_with_poly_data(&w, run, context)
	torn := 0
	for !thread.is_done(threads[0]) || !thread.is_done(threads[1]) {
		folder := fmt.tprintf("%s-state/tzt/session", desk.dir)
		names, _ := os.read_all_directory_by_path(folder, context.temp_allocator)
		for name in names {
			if !strings.has_suffix(name.name, ".session") do continue
			text := testkit.content("", name.fullpath[1:])
			if !strings.has_prefix(text, "tzt-session 1\n") || !strings.contains(text, "\nend ") do torn += 1
		}
	}
	for running in threads do thread.destroy(running)
	testing.expect_value(t, torn, 0)
	for &w in writers {
		testing.expect_value(t, w.failed, 0)
		testkit.stop(&w.k)
	}
	saved(t, desk) // and no temporary file is left

	k: testkit.Kit
	testkit.start(&k, 40, 120)
	testkit.press(&k, ":session\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect(t, k.e.current.path != "")
	testkit.stop(&k)
}
