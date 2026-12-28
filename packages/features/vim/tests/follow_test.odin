package vim_tests

// The text changes, or another one comes into view, in the middle of a command.

import "core:fmt"
import "core:testing"
import "core:time"
import "tzt:editor"
import "tzt:testkit"

// opened shows a file with text, and is ready to notice changes to it.
@(private = "file")
opened :: proc(t: ^testing.T, k: ^testkit.Kit, name, text: string) -> (dir: string) {
	dir = testkit.scratch(t, name)
	testkit.write(t, dir, "f", text)
	testkit.start(k)
	testkit.open(k, fmt.tprintf("%s/f", dir))
	testkit.wait_until(k, proc(_: ^testkit.Kit) -> bool {return false}, 350 * time.Millisecond)
	return
}

@(private = "file")
closed :: proc(k: ^testkit.Kit, dir: string) {
	testkit.stop(k)
	testkit.discard(dir)
}

// changes_outside lets another program write the file, and waits for it to be
// loaded again.
@(private = "file")
changes_outside :: proc(t: ^testing.T, k: ^testkit.Kit, dir, text: string, loc := #caller_location) {
	was := k.e.current.version
	testkit.write(t, dir, "f", text)
	for _ in 0 ..< 100 {
		if k.e.current.version != was do break
		testkit.wait_until(k, proc(_: ^testkit.Kit) -> bool {return false}, 50 * time.Millisecond)
	}
	testing.expect_value(t, testkit.text(k), text, loc)
}

@(test)
surround_goes_along_with_its_text :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir := opened(t, &k, "follow-surround", "one two\n")
	defer closed(&k, dir)
	testkit.send(&k, "wysiw")
	changes_outside(t, &k, dir, "a longer line\none two\n")
	testkit.send(&k, ")")
	testing.expect_value(t, testkit.text(&k), "a longer line\none (two)\n")
	// A tag leaves more time.
	testkit.press(&k, ":w\r")
	testkit.send(&k, "gg0ysiwtdi")
	changes_outside(t, &k, dir, "one\na longer line\none (two)\n")
	testkit.send(&k, "v>")
	testing.expect_value(t, testkit.text(&k), "one\n<div>a</div> longer line\none (two)\n")
}

@(test)
surround_gives_up_when_its_text_is_gone :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir := opened(t, &k, "follow-gone", "one two three\nfour five six\n")
	defer closed(&k, dir)
	testkit.send(&k, "jwysiw")
	changes_outside(t, &k, dir, "x\n")
	testkit.send(&k, ")")
	testing.expect_value(t, testkit.text(&k), "x\n")
	testing.expect(t, k.e.message.error)
	testkit.send(&k, "ysiw)") // and nothing is left of the command
	testing.expect_value(t, testkit.text(&k), "(x)\n")
}

@(test)
surround_gives_up_when_a_list_arrives :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.put(&k, "one two three\nfour five six\n")
	testkit.press(&k, "jwysiw")
	first := k.e.current
	editor.new_scratch(&k.e, "[references]", {dismissable = true, list = true}, nil, transmute([]u8)string("a:1: x"))
	editor.collect(&k.e) // settles, as after the job that made the list
	testkit.send(&k, ")")
	testing.expect_value(t, testkit.text(&k), "a:1: x")
	testing.expect(t, k.e.message.error)
	editor.show(&k.e, first)
	testing.expect_value(t, testkit.text(&k), "one two three\nfour five six\n")
}

@(test)
a_filter_runs_only_on_the_lines_chosen :: proc(t: ^testing.T) {
	NEW :: "zero\nx\ny\none\ntwo\nc\nb\na\n"
	k: testkit.Kit
	dir := opened(t, &k, "follow-filter", "one\ntwo\nc\nb\na\n")
	defer closed(&k, dir)
	testkit.send(&k, "jj!Gsort")
	changes_outside(t, &k, dir, NEW)
	testkit.press(&k, "\r")
	testing.expect_value(t, testkit.text(&k), NEW)
	testing.expect(t, k.e.message.error)
	testkit.press(&k, "gg5j!Gsort\r")
	testing.expect_value(t, testkit.text(&k), "zero\nx\ny\none\ntwo\na\nb\nc\n")
}

@(test)
a_selection_goes_along_with_its_text :: proc(t: ^testing.T) {
	OLD :: "one\ntwo\nthree\nfour\n"
	for c in ([][4]string{
		// keys, the text from outside, keys, the text after
		{"jjve", "日本語日本語\n" + OLD, "d", "日本語日本語\none\ntwo\n\nfour\n"},
		{"jjveo", "日本語日本語\n" + OLD, "ld", "日本語日本語\none\ntwo\nt\nfour\n"}, // the other end first
		{"jjV", "日本語日本語\n" + OLD, "d", "日本語日本語\none\ntwo\nfour\n"},
		{"j\x16j", "日本語日本語\n" + OLD, "d", "日本語日本語\none\nwo\nhree\nfour\n"},
		{"jve", OLD + "five\n", "d", "one\n\nthree\nfour\nfive\n"}, // behind it
		{"jve", "one\ntwo\nfour\n", "d", "one\n\nfour\n"},
		// Lines stay selected when what is in them changes.
		{"jVj", "one\n日本\nthree\nfour\n", "d", "one\nfour\n"},
		{"jVj", "one\n2\n2\n3\nfour\n", "d", "one\nfour\n"},
		{"jjVk", "one\n2\nfour\n", "d", "one\nfour\n"},
		{"GVgg", "日", "d", ""},
		{"GV", "one\ntwo\nthree\n4\n5\n", "d", "one\ntwo\nthree\n"},
	}) {
		k: testkit.Kit
		dir := opened(t, &k, "follow-visual", OLD)
		defer closed(&k, dir)
		testkit.send(&k, c[0])
		changes_outside(t, &k, dir, c[1])
		testkit.send(&k, c[2])
		testing.expectf(t, testkit.text(&k) == c[3], "%q: %q, not %q", c[0], testkit.text(&k), c[3])
		testing.expect_value(t, k.e.mode, editor.NORMAL)
	}
}

@(test)
a_selection_ends_when_its_text_changes :: proc(t: ^testing.T) {
	for c in ([][2]string{
		{"jve", "one\ntXo\nthree\n"},
		{"j\x16l", "one\ntXo\nthree\n"},
		{"jviw++", "one\ntXo\nthree\n"},
		{"jV", "zero\none\n2\nthree\n"}, // lines beside it, too
		{"jV", "one\n2\n3\n"},
		{"jV", "one\nthree\n"}, // gone
	}) {
		keys := c[0]
		k: testkit.Kit
		dir := opened(t, &k, "follow-lost", "one\ntwo\nthree\n")
		defer closed(&k, dir)
		testkit.send(&k, keys)
		changes_outside(t, &k, dir, c[1])
		testing.expect_value(t, k.e.mode, editor.NORMAL)
		testing.expect_value(t, k.e.current.view.selection, [2]int{})
		testing.expectf(t, k.e.message.error, "%q: nobody is told", keys)
	}
}

// A log goes on while something in it is selected.
@(test)
a_selection_stays_while_text_is_added_behind :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	d := editor.new_scratch(&k.e, "log", {}, nil, transmute([]u8)string("one\ntwo"))
	testkit.press(&k, "jve")
	selected := d.view.selection
	for _ in 0 ..< 1500 do editor.append_text(&k.e, d, " more\n", follow = true)
	editor.collect(&k.e)
	testing.expect_value(t, k.e.mode, editor.VISUAL)
	testing.expect_value(t, d.view.selection, selected)
}

@(test)
marks_and_jumps_go_along_with_their_lines :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	for c in ([][3]string{
		{"jjlma", "ggOnew\e", "`a"},
		{"jjlma", "ggdd", "`a"},
		{"jjlma", "ggdGihi\e", "`a"},
		{"jjlma", "gg>G", "`a"}, // one change of many lines
		{"jjlma", "Gonew\e", "'a"},
		{"jjl", "GggOnew\e", "\x0f\x0f"}, // over the last line
	}) {
		testkit.put(&k, "")
		testkit.press(&k, "\e")
		editor.insert(&k.e, 0, len(testkit.text(&k)), "one\ntwo\n漢字\nfour\n")
		editor.move(k.e.current, 0)
		testkit.press(&k, c[0])
		testkit.press(&k, c[1])
		testkit.press(&k, c[2])
		d := k.e.current
		line := editor.word_at_cursor(d)
		want := "hi" if c[1] == "ggdGihi\e" else "漢字"
		testing.expectf(t, line == want, "%q: at %q in %q", c, line, testkit.text(&k))
	}
}

// A command on a key shows another document: the selection stays behind, in
// every kind of Visual mode.
@(test)
a_key_that_shows_another_document_ends_the_selection :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	editor.add_command(&k.e, "elsewhere", {run = proc(e: ^editor.Editor, _: rawptr, _: string, _: bool) {
		editor.new_scratch(e, "[elsewhere]", {}, nil, transmute([]u8)string("a\nb\n"))
	}, description = "show another text"})
	for mode in editor.COMMAND_MODES do editor.add_key(&k.e, mode, "gX", "elsewhere", "", "show another text")
	for keys in ([?]string{"v", "V", "\x16"}) {
		editor.new_scratch(&k.e, "[here]", {}, nil, transmute([]u8)string("one\ntwo\nthree\n"))
		testkit.press(&k, keys)
		testkit.press(&k, "jgX")
		testing.expect_value(t, k.e.current.path, "[elsewhere]")
		testing.expectf(t, k.e.mode == editor.NORMAL, "%q: still %s", keys, k.e.mode)
	}
}

// What is typed on the lines below a block is what was typed, not what came
// from outside.
@(test)
a_block_insert_is_not_repeated_after_a_change_from_outside :: proc(t: ^testing.T) {
	k: testkit.Kit
	dir := opened(t, &k, "follow-block", "one\ntwo\nthree\n")
	defer closed(&k, dir)
	testkit.send(&k, "\x16jI")
	changes_outside(t, &k, dir, "ZZone\ntwo\nthree\n")
	testkit.send(&k, "x\e")
	testing.expect_value(t, testkit.text(&k), "xZZone\ntwo\nthree\n")
}
