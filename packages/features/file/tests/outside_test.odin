package file_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"
import "tzt:editor"
import "tzt:rope"
import "tzt:testkit"

// Longer than a change needs to be noticed, waited for and acted on.
@(private = "file")
CALM :: 350 * time.Millisecond

@(private = "file")
begin :: proc(t: ^testing.T, k: ^testkit.Kit, name, content: string) -> (dir: string, d: ^editor.Document) {
	dir = testkit.scratch(t, name)
	testkit.write(t, dir, "f", content)
	testkit.start(k)
	testkit.open(k, fmt.tprintf("%s/f", dir))
	pass(k, CALM) // watching begins
	return dir, k.e.current
}

// pass lets time go by for the timers, the watcher and the jobs.
@(private = "file")
pass :: proc(k: ^testkit.Kit, time_to_pass: time.Duration) {
	testkit.wait_until(k, proc(_: ^testkit.Kit) -> bool {return false}, time_to_pass)
}

@(private = "file")
content_of :: proc(d: ^editor.Document) -> string {
	return string(rope.read(d.text, 0, make([]u8, rope.length(d.text), context.temp_allocator)))
}

// becomes waits until the document has the text want.
@(private = "file")
becomes :: proc(t: ^testing.T, k: ^testkit.Kit, d: ^editor.Document, want: string, loc := #caller_location) {
	Wish :: struct {
		d:    ^editor.Document,
		want: string,
	}
	wish := Wish{d, want}
	context.user_ptr = &wish
	ok := testkit.wait_until(k, proc(_: ^testkit.Kit) -> bool {
		wish := (^Wish)(context.user_ptr)
		return content_of(wish.d) == wish.want
	})
	testing.expectf(t, ok, "the text is still %q", content_of(d)[:min(rope.length(d.text), 60)], loc = loc)
}

@(private = "file")
notices :: proc(t: ^testing.T, k: ^testkit.Kit, d: ^editor.Document, want: string, loc := #caller_location) {
	Wish :: struct {
		d:    ^editor.Document,
		want: string,
	}
	wish := Wish{d, want}
	context.user_ptr = &wish
	ok := testkit.wait_until(k, proc(_: ^testkit.Kit) -> bool {
		wish := (^Wish)(context.user_ptr)
		return wish.d.notice == wish.want if wish.want == "" else strings.contains(wish.d.notice, wish.want)
	})
	testing.expectf(t, ok, "the notice is %q", d.notice, loc = loc)
}

// put_in_place writes the way editors and git do: a new file takes the name.
@(private = "file")
put_in_place :: proc(t: ^testing.T, dir, name, content: string) {
	testkit.write(t, dir, ".new", content)
	ok := posix.rename(fmt.ctprintf("%s/.new", dir), fmt.ctprintf("%s/%s", dir, name)) == 0
	testing.expect(t, ok, "rename")
}

@(test)
a_clean_document_follows_the_disk :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir, d := begin(t, &k, "follow", "one\ntwo\nthree\n")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	testkit.press(&k, "j")

	testkit.write(t, dir, "f", "ONE\ntwo\nthree\n") // in place
	becomes(t, &k, d, "ONE\ntwo\nthree\n")
	testing.expect(t, !editor.modified(d) && d.notice == "")
	testing.expect_value(t, rope.line_of(d.text, d.view.cursor), 1)
	testing.expect(t, strings.contains(k.e.message.text, "changed outside, loaded again"), k.e.message.text)
	put_in_place(t, dir, "f", "ONE\nTWO\nthree\n") // renamed over it
	becomes(t, &k, d, "ONE\nTWO\nthree\n")
	put_in_place(t, dir, "f", "ONE\nTWO\nTHREE\n") // and the new file is watched too
	becomes(t, &k, d, "ONE\nTWO\nTHREE\n")

	// Undo goes back through all of them, and what it finds can be saved.
	testkit.press(&k, "u")
	testing.expect_value(t, testkit.text(&k), "ONE\nTWO\nthree\n")
	testkit.press(&k, "uu")
	testing.expect_value(t, testkit.text(&k), "one\ntwo\nthree\n")
	testing.expect(t, editor.modified(d))
	testkit.press(&k, ":w\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, testkit.content(dir, "f"), "one\ntwo\nthree\n")
}

@(test)
unsaved_changes_are_never_touched :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir, d := begin(t, &k, "keep", "one\ntwo\n")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	testkit.press(&k, "x")
	testkit.write(t, dir, "f", "outside\ntwo\n")
	notices(t, &k, d, "changed outside")
	testing.expect(t, k.e.message.error && strings.contains(k.e.message.text, "unsaved changes stay"), k.e.message.text)
	testing.expect_value(t, testkit.text(&k), "ne\ntwo\n")

	// The warning outlives keys, and saving still refuses.
	testkit.press(&k, "jk")
	testing.expect_value(t, k.e.message.text, "")
	testing.expect(t, strings.contains(testkit.row(&k, 22), "[changed outside, see :changes]"), testkit.row(&k, 22))
	testkit.press(&k, ":w\r")
	testing.expect(t, k.e.message.error && strings.contains(k.e.message.text, "changed outside"), k.e.message.text)
	testing.expect_value(t, testkit.content(dir, "f"), "outside\ntwo\n")
	testkit.press(&k, ":q\r")
	testing.expect(t, !k.e.quit)
	pass(&k, CALM)
	testing.expect_value(t, testkit.text(&k), "ne\ntwo\n")
	testing.expect(t, d.notice != "")

	// Insisting solves it.
	testkit.press(&k, ":w!\r")
	testing.expect(t, d.notice == "" && !editor.modified(d))
	testing.expect_value(t, testkit.content(dir, "f"), "ne\ntwo\n")
	pass(&k, CALM)
	testing.expect(t, d.notice == "" && !editor.modified(d))

	// So does taking the other text, and undo has ours.
	testkit.press(&k, "x")
	testkit.write(t, dir, "f", "again\n")
	notices(t, &k, d, "changed outside")
	testkit.press(&k, ":e!\r")
	testing.expect(t, d.notice == "" && !editor.modified(d))
	testing.expect_value(t, testkit.text(&k), "again\n")
	testkit.press(&k, "u")
	testing.expect_value(t, testkit.text(&k), "e\ntwo\n")
}

// Taking the changes back makes the document clean, so it gets the new text.
// What was typed is not lost by that.
@(test)
undone_changes_survive_a_reload :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir, d := begin(t, &k, "undone", "one\n")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	testkit.press(&k, "Amine\x1bohours\x1b")
	testkit.write(t, dir, "f", "outside\n")
	notices(t, &k, d, "changed outside")
	testkit.press(&k, "uu")
	testing.expect_value(t, testkit.text(&k), "one\n")
	becomes(t, &k, d, "outside\n")
	testing.expect(t, d.notice == "" && !editor.modified(d))
	testkit.press(&k, "u")
	testing.expect_value(t, testkit.text(&k), "one\n")
	testkit.press(&k, "u")
	testing.expect_value(t, testkit.text(&k), "onemine\nhours\n")
	testkit.press(&k, "u")
	testing.expect_value(t, testkit.text(&k), "onemine\n")
	testkit.press(&k, "\x12\x12\x12")
	testing.expect_value(t, testkit.text(&k), "outside\n")
	testing.expect(t, !editor.modified(d))
}

// What the person types while the new text is loading stays.
@(test)
typing_wins_over_a_reload :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir, d := begin(t, &k, "race", "one\n")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	for round in 0 ..< 10 {
		testkit.write(t, dir, "f", fmt.tprintf("outside %d\n", round))
		// The reload has started, but its end was not taken in yet.
		loading := testkit.wait_until(&k, proc(k: ^testkit.Kit) -> bool {return k.e.jobs.running > 0})
		testing.expect(t, loading, "no reload")
		before := testkit.text(&k)
		testkit.send(&k, "imine \x1b")
		notices(t, &k, d, "changed outside")
		testing.expect_value(t, testkit.text(&k), fmt.tprintf("mine %s", before))
		testkit.press(&k, "u")
		becomes(t, &k, d, fmt.tprintf("outside %d\n", round))
	}
}

@(test)
our_own_saves_are_no_news :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir, d := begin(t, &k, "own", "one\n")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	for round in 0 ..< 12 {
		testkit.press(&k, "ix\x1b:w\r")
		testing.expect(t, !k.e.message.error, k.e.message.text)
		testkit.press(&k, "iy\x1b") // unsaved again before the watcher speaks
		pass(&k, time.Duration(round * 25) * time.Millisecond)
		testing.expect_value(t, d.notice, "")
	}
	steps := len(d.undo)
	pass(&k, CALM)
	testing.expect_value(t, d.notice, "")
	testing.expect_value(t, len(d.undo), steps)
	testing.expect_value(t, strings.count(testkit.text(&k), "x"), 12)

	// A save right on top of a change from outside is refused or comes first,
	// but never hides that change.
	testkit.press(&k, ":w\r")
	for round in 0 ..< 10 {
		testkit.press(&k, "iz\x1b")
		testkit.send(&k, ":w\r")
		outside := fmt.tprintf("outside %d\n", round)
		time.sleep(time.Duration(round) * time.Millisecond)
		put_in_place(t, dir, "f", outside)
		testkit.press(&k, "")
		pass(&k, CALM)
		if editor.modified(d) {
			testing.expect(t, d.notice != "", "nobody was told")
			testkit.press(&k, ":e!\r")
		}
		if testkit.content(dir, "f") == outside do testing.expect_value(t, testkit.text(&k), outside)
		else do testing.expect(t, strings.has_prefix(testkit.text(&k), "z"))
		testing.expect_value(t, testkit.content(dir, "f"), testkit.text(&k))
	}
}

@(test)
a_burst_is_one_change :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir, d := begin(t, &k, "burst", "start\n")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	for i in 0 ..< 20 {
		testkit.write(t, dir, "f", fmt.tprintf("write %d\n", i))
		pass(&k, 10 * time.Millisecond)
	}
	becomes(t, &k, d, "write 19\n")
	testing.expect_value(t, len(d.undo), 1)

	// The same text again is no step, and no message.
	testkit.press(&k, "l")
	testkit.write(t, dir, "f", "write 19\n")
	pass(&k, CALM)
	testing.expect_value(t, len(d.undo), 1)
	testing.expect_value(t, k.e.message.text, "")

	// With unsaved changes it is no reason to warn either, nor to refuse.
	testkit.press(&k, "x")
	testkit.write(t, dir, "f", "write 19\n")
	pass(&k, CALM)
	testing.expect_value(t, d.notice, "")
	testkit.press(&k, ":w\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
}

// A writer that takes its time, longer than any wait here, but does not pause.
@(test)
a_slow_writer_is_waited_for :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir, d := begin(t, &k, "slow", "good\n")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	version := d.version
	path := fmt.ctprintf("%s/f", dir)
	fd := posix.open(path, {.WRONLY, .TRUNC})
	LINES :: 150
	for _ in 0 ..< LINES {
		posix.write(fd, raw_data(string("line\n")), 5)
		pass(&k, 10 * time.Millisecond)
		testing.expect_value(t, d.version, version)
	}
	posix.close(fd)
	becomes(t, &k, d, strings.repeat("line\n", LINES, context.temp_allocator))
	testing.expect_value(t, d.version, version + 1)
	testkit.press(&k, "u")
	testing.expect_value(t, testkit.text(&k), "good\n")
}

// Somebody writes the file while our save is on its way to the disk. It is a
// large one, so that there is time for that.
@(test)
a_save_looks_again_before_it_replaces :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir, d := begin(t, &k, "late", "small\n")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	editor.insert(&k.e, 0, 0, strings.repeat("a line of a large text\n", 3 << 20, context.temp_allocator))
	testkit.send(&k, ":w\r")
	begun := false
	for start := time.tick_now(); !begun && time.tick_since(start) < 10 * time.Second; {
		entries, _ := os.read_all_directory_by_path(dir, context.temp_allocator)
		begun = len(entries) > 1
	}
	testing.expect(t, begun, "the save never began")
	testkit.write(t, dir, "f", "from outside\n")
	testkit.press(&k, "")
	testing.expect(t, k.e.message.error && strings.contains(k.e.message.text, "changed outside"), k.e.message.text)
	testing.expect_value(t, testkit.content(dir, "f"), "from outside\n")
	testing.expect(t, editor.modified(d))
	entries, _ := os.read_all_directory_by_path(dir, context.temp_allocator)
	testing.expect_value(t, len(entries), 1)
	notices(t, &k, d, "changed outside")
}

// A file that is written piece by piece is never shown while its writer still
// writes: every text that appears is a whole one.
@(test)
half_a_file_is_not_shown :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir, d := begin(t, &k, "half", "good\n")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	Writer :: struct {
		path: cstring,
		stop: bool,
	}
	writer := Writer{path = fmt.ctprintf("%s/f", dir)}
	WHOLE :: 4000
	worker := thread.create_and_start_with_poly_data(&writer, proc(w: ^Writer) {
		for round := 0; !sync.atomic_load(&w.stop); round += 1 {
			fd := posix.open(w.path, {.WRONLY, .TRUNC})
			line := fmt.tprintf("%6d\n", round)
			for _ in 0 ..< WHOLE do posix.write(fd, raw_data(line), len(line))
			posix.close(fd)
			time.sleep(140 * time.Millisecond)
			free_all(context.temp_allocator)
		}
	})
	seen, last := 0, d.version
	begun := time.tick_now()
	for time.tick_since(begun) < 2 * time.Second {
		pass(&k, 5 * time.Millisecond)
		if d.version == last do continue
		last = d.version
		seen += 1
		text := content_of(d)
		testing.expect_value(t, len(text), 7 * WHOLE)
		testing.expect_value(t, strings.count(text, text[:7]), WHOLE)
		free_all(context.temp_allocator)
	}
	sync.atomic_store(&writer.stop, true)
	thread.join(worker)
	thread.destroy(worker)
	testing.expect(t, seen > 0, "nothing was loaded at all")
	pass(&k, CALM)
	testing.expect_value(t, d.notice, "")
}

@(test)
removed_and_back :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir, d := begin(t, &k, "removed", "one\n")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	path := fmt.tprintf("%s/f", dir)
	os.remove(path)
	notices(t, &k, d, "removed outside")
	testing.expect_value(t, testkit.text(&k), "one\n")
	testing.expect(t, strings.contains(testkit.row(&k, 22), "[removed outside]"))
	testkit.press(&k, ":w\r")
	testing.expect(t, k.e.message.error && strings.contains(k.e.message.text, "removed outside"), k.e.message.text)

	testkit.write(t, dir, "f", "one\n")
	notices(t, &k, d, "")
	os.remove(path)
	notices(t, &k, d, "removed outside")
	testkit.write(t, dir, "f", "new\n")
	becomes(t, &k, d, "new\n")
	testing.expect_value(t, d.notice, "")

	// The same with unsaved changes.
	testkit.press(&k, "x")
	os.remove(path)
	notices(t, &k, d, "removed outside")
	testkit.write(t, dir, "f", "newer\n")
	notices(t, &k, d, "changed outside")
	testing.expect_value(t, testkit.text(&k), "ew\n")
	os.remove(path)
	notices(t, &k, d, "removed outside")
	testkit.press(&k, ":w!\r")
	testing.expect_value(t, testkit.content(dir, "f"), "ew\n")
	pass(&k, CALM)
	testing.expect_value(t, d.notice, "")

	// Its whole directory goes and comes.
	testkit.open(&k, fmt.tprintf("%s/sub/g", dir))
	g := k.e.current
	testing.expect(t, strings.contains(k.e.message.text, "new file"), k.e.message.text)
	pass(&k, CALM)
	testing.expect_value(t, g.notice, "")
	os.make_directory(fmt.tprintf("%s/sub", dir))
	testkit.write(t, dir, "sub/g", "from outside\n")
	becomes(t, &k, g, "from outside\n")
	os.remove_all(fmt.tprintf("%s/sub", dir))
	notices(t, &k, g, "removed outside")
	testing.expect_value(t, testkit.text(&k), "from outside\n")
}

@(test)
what_cannot_be_read_stays :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir, d := begin(t, &k, "unreadable", "one\n")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	path := fmt.ctprintf("%s/f", dir)

	// The permission alone changes nothing for the text.
	posix.chmod(path, {})
	pass(&k, CALM)
	testing.expect_value(t, d.notice, "")
	posix.chmod(path, {.IRUSR, .IWUSR})

	// Changed by somebody who still may, and readable again later.
	writer := posix.open(path, {.WRONLY, .TRUNC})
	posix.chmod(path, {})
	pass(&k, CALM) // it is empty now, and that cannot be read
	posix.write(writer, raw_data(string("two\n")), 4)
	posix.close(writer)
	notices(t, &k, d, "not read: ")
	testing.expect_value(t, testkit.text(&k), "one\n")
	posix.chmod(path, {.IRUSR, .IWUSR})
	becomes(t, &k, d, "two\n")
	testing.expect_value(t, d.notice, "")

	// A new file that we may not read cannot even be watched: :e asks again.
	testkit.write(t, dir, ".new", "secret\n")
	posix.chmod(fmt.ctprintf("%s/.new", dir), {})
	posix.rename(fmt.ctprintf("%s/.new", dir), path)
	notices(t, &k, d, "not read: ")
	testing.expect(t, strings.contains(d.notice, "ermission denied"), d.notice)
	testing.expect_value(t, testkit.text(&k), "two\n")
	posix.chmod(path, {.IRUSR, .IWUSR})
	testkit.press(&k, ":e\r")
	testing.expect_value(t, testkit.text(&k), "secret\n")
	testing.expect_value(t, d.notice, "")
	put_in_place(t, dir, "f", "open again\n")
	becomes(t, &k, d, "open again\n")
	testing.expect_value(t, d.notice, "")

	// A directory took its name.
	os.remove(string(path))
	os.make_directory(string(path))
	notices(t, &k, d, "not read: ")
	testing.expect_value(t, testkit.text(&k), "open again\n")
}

@(test)
links_are_followed :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "links")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a", "a\n")
	testkit.write(t, dir, "b", "b\n")
	link := fmt.ctprintf("%s/link", dir)
	posix.symlink("a", link)
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.open(&k, string(link))
	d := k.e.current
	pass(&k, CALM)
	put_in_place(t, dir, "a", "a new a\n")
	becomes(t, &k, d, "a new a\n")
	posix.symlink("b", fmt.ctprintf("%s/.link", dir))
	posix.rename(fmt.ctprintf("%s/.link", dir), link)
	becomes(t, &k, d, "b\n")
	testkit.press(&k, "x:w\r")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, testkit.content(dir, "b"), "\n")
	testing.expect_value(t, testkit.content(dir, "a"), "a new a\n")
	pass(&k, CALM)
	testing.expect_value(t, d.notice, "")
}

@(test)
a_file_that_grows_huge_waits_to_be_asked :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir, d := begin(t, &k, "huge", "small\n")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	SIZE :: 65 << 20
	posix.truncate(fmt.ctprintf("%s/f", dir), SIZE)
	notices(t, &k, d, ":e loads it")
	testing.expect_value(t, testkit.text(&k), "small\n")
	testkit.press(&k, ":w\r")
	testing.expect(t, k.e.message.error)
	testkit.press(&k, ":e\r")
	testing.expect_value(t, rope.length(d.text), SIZE)
	testing.expect_value(t, d.notice, "")
	testkit.write(t, dir, "f", "small again\n")
	becomes(t, &k, d, "small again\n")
}

@(test)
every_pane_keeps_its_place :: proc(t: ^testing.T) {
	b := strings.builder_make(context.temp_allocator)
	for i in 1 ..= 100 do fmt.sbprintf(&b, "line %d\n", i)
	k: testkit.Kit
	dir, d := begin(t, &k, "panes", strings.to_string(b))
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	testkit.press(&k, "20G:split\r80G")
	testkit.row(&k, 0)
	outside := strings.concatenate({"a new first line\n", strings.to_string(b)[len("line 1\n"):]}, context.temp_allocator)
	testkit.write(t, dir, "f", outside)
	becomes(t, &k, d, outside)
	testing.expect_value(t, rope.line_of(d.text, d.view.cursor), 79)
	testkit.press(&k, "\x17k")
	testing.expect_value(t, rope.line_of(d.text, d.view.cursor), 19)
	testing.expect_value(t, k.e.current, d)
}

// Documents that are not shown follow too, without a word; closed ones do not.
@(test)
hidden_and_closed_documents :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir, d := begin(t, &k, "hidden", "one\n")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	testkit.write(t, dir, "g", "other\n")
	testkit.open(&k, fmt.tprintf("%s/g", dir))
	testkit.press(&k, "l")
	testkit.write(t, dir, "f", "two\n")
	becomes(t, &k, d, "two\n")
	testing.expect_value(t, k.e.message.text, "")
	testing.expect_value(t, testkit.text(&k), "other\n")

	// Closed while its reload runs, and before it is even noticed.
	testkit.write(t, dir, "f", "three\n")
	testkit.wait_until(&k, proc(k: ^testkit.Kit) -> bool {return k.e.jobs.running > 0})
	testing.expect(t, editor.close_document(&k.e, d))
	pass(&k, CALM)
	testkit.write(t, dir, "g", "more\n")
	testing.expect(t, editor.close_document(&k.e, k.e.current))
	pass(&k, CALM)

	// A new name is watched instead of the old one.
	testkit.open(&k, fmt.tprintf("%s/g", dir))
	testkit.press(&k, fmt.tprintf(":w %s/h\r", dir))
	pass(&k, CALM)
	testkit.write(t, dir, "g", "not ours\n")
	pass(&k, CALM)
	testing.expect_value(t, testkit.text(&k), "more\n")
	testkit.write(t, dir, "h", "ours\n")
	becomes(t, &k, k.e.current, "ours\n")
}

@(test)
changes_shows_both_sides :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir, d := begin(t, &k, "changes", "1\n2\n3\n4\n5\n6\n7\n8\n9\n")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	testkit.press(&k, ":changes\r")
	testing.expect(t, strings.contains(k.e.message.text, "no differences"), k.e.message.text)
	testing.expect_value(t, k.e.current, d)

	testkit.press(&k, "8GAmine\x1b")
	testkit.write(t, dir, "f", "1\nTWO\n3\n4\n5\n6\n7\n8\n9\n")
	notices(t, &k, d, "changed outside")
	testkit.press(&k, ":changes\r")
	want := "# f: - on the disk, + here  [Enter: go there]\n@@ -1,9 +1,9 @@\n 1\n-TWO\n+2\n 3\n 4\n 5\n 6\n 7\n-8\n+8mine\n 9\n"
	testing.expect_value(t, testkit.text(&k), want)
	testing.expect(t, !editor.modified(k.e.current))
	testkit.press(&k, "/8mine\r\r")
	testing.expect_value(t, k.e.current, d)
	testing.expect_value(t, rope.line_of(d.text, d.view.cursor), 7)
	testkit.press(&k, ":changes\r\x1b")
	testing.expect_value(t, k.e.current, d)

	os.remove(fmt.tprintf("%s/f", dir))
	testkit.press(&k, ":changes\r")
	testing.expect(t, k.e.message.error && strings.contains(k.e.message.text, "not on the disk"), k.e.message.text)
	testkit.press(&k, ":enew\r")
	editor.new_scratch(&k.e, "", {}, nil, nil)
	testkit.press(&k, ":changes\r")
	testing.expect(t, k.e.message.error && strings.contains(k.e.message.text, "nothing on the disk"), k.e.message.text)
}

// Nothing is left waiting once a change is dealt with.
@(test)
it_is_quiet_afterwards :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir, d := begin(t, &k, "quiet", "one\n")
	defer testkit.discard(dir)
	defer testkit.stop(&k)
	testkit.write(t, dir, "f", "two\n")
	becomes(t, &k, d, "two\n")
	pass(&k, CALM)
	testing.expect_value(t, editor.timeout_ms(&k.e), -1)
	testing.expect_value(t, k.e.jobs.running, 0)
}
