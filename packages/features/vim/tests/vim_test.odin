package vim_tests

import "core:strconv"
import "core:strings"
import "core:testing"
import "tzt:buffer"
import "tzt:editor"
import "tzt:rope"
import "tzt:testkit"

// What Neovim does with the same text and keys: scripts/vim_oracle.py.
@(private = "file")
EXPECTED :: #load("expected.tsv", string)

@(private = "file")
unescape :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for i := 0; i < len(s); i += 1 {
		if s[i] != '\\' {
			strings.write_byte(&b, s[i])
			continue
		}
		i += 1
		switch s[i] {
		case 'n':
			strings.write_byte(&b, '\n')
		case 'r':
			strings.write_byte(&b, '\r')
		case 't':
			strings.write_byte(&b, '\t')
		case 'e':
			strings.write_byte(&b, 0x1b)
		case 'x':
			code, _ := strconv.parse_uint(s[i + 1:i + 3], 16)
			strings.write_byte(&b, u8(code))
			i += 2
		case 'u':
			code, _ := strconv.parse_uint(s[i + 1:i + 5], 16)
			strings.write_rune(&b, rune(code))
			i += 4
		case:
			strings.write_byte(&b, s[i])
		}
	}
	return strings.to_string(b)
}

@(test)
keys_do_what_neovim_does :: proc(t: ^testing.T) {
	all := EXPECTED
	for line in strings.split_lines_iterator(&all) {
		fields := strings.split(line, "\t", context.temp_allocator)
		k: testkit.Kit
		testkit.start(&k)
		testkit.put(&k, unescape(fields[0]))
		testkit.press(&k, unescape(fields[1]))
		text, want := testkit.text(&k), unescape(fields[2])
		cursor, _ := strconv.parse_int(fields[3])
		at := k.e.current.view.cursor
		testing.expectf(t, text == want, "%s + %s: text %q, Neovim %q", fields[0], fields[1], text, want)
		if text == want do testing.expectf(t, at == cursor, "%s + %s: cursor %d, Neovim %d in %q", fields[0], fields[1], at, cursor, text)
		testkit.stop(&k)
	}
}

// What has no counterpart in a comparison with Neovim's files.
@(test)
the_end_of_the_document :: proc(t: ^testing.T) {
	expect :: proc(t: ^testing.T, before: string, keys: []string, after: string, loc := #caller_location) {
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		testkit.put(&k, before)
		for part in keys do testkit.press(&k, part)
		testing.expect_value(t, testkit.text(&k), after, loc)
	}
	expect(t, "", {"ione\rtwo\rthree"}, "one\ntwo\nthree\n")
	expect(t, "abc", {"ox"}, "abc\nx\n")
	expect(t, "", {"i\x1b[200~a\r\nb\r\x1b[201~c"}, "a\nb\nc\n")
	expect(t, "one\ntwo\n", {"jI\x7f"}, "onetwo\n")
	expect(t, "x\n", {"ddiy"}, "y")
	expect(t, "", {"x", "dd", "dw", "p", "J", "%", "diw", "u", "b", "e", "}", "~"}, "")
}

@(private = "file")
close_document :: proc(e: ^editor.Editor, target: ^editor.Document) {
	if e.previous == target do e.previous = nil
	for d, i in e.documents {
		if d != target do continue
		ordered_remove(&e.documents, i)
		if d.source.forget != nil do d.source.forget(d.source_state)
		buffer.destroy(&d.buffer)
		delete(d.path)
		free(d)
		return
	}
}

@(test)
marks_jump_and_switch_documents :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "vim-marks")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a.txt", "  alpha\n    beta\ngamma\n")
	testkit.write(t, dir, "b.txt", "first\n  second\n")

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	// Unset mark fails clearly.
	testkit.press(&k, "'z")
	testing.expect(t, k.e.message.error, "unset 'z should fail")
	testkit.press(&k, "`z")
	testing.expect(t, k.e.message.error, "unset `z should fail")

	testkit.open(&k, strings.concatenate({dir, "/a.txt"}, context.temp_allocator))
	doc_a := k.e.current

	// Set mark 'a' on line 1 col 6 ('t' of "    beta").
	testkit.press(&k, "j6lma")
	testing.expect_value(t, k.e.current.view.cursor, 14)

	// Jump to exact byte offset vs first non-blank on the same document.
	testkit.press(&k, "gg`a")
	testing.expect_value(t, k.e.current.view.cursor, 14)
	testkit.press(&k, "gg'a")
	testing.expect_value(t, k.e.current.view.cursor, 12) // 'b' of "    beta"

	// Open second document, then jump back to mark 'a' across documents.
	testkit.open(&k, strings.concatenate({dir, "/b.txt"}, context.temp_allocator))
	doc_b := k.e.current
	testing.expect(t, doc_b != doc_a, "opened b.txt")

	testkit.press(&k, "`a")
	testing.expect_value(t, k.e.current, doc_a)
	testing.expect_value(t, k.e.current.view.cursor, 14)

	// Shrink doc_a so mark offset 14 is past EOF and verify clamping.
	testkit.press(&k, "ggdG")
	testkit.put(&k, "hi\n")
	testkit.press(&k, "`a")
	testing.expect_value(t, k.e.current.view.cursor, 1) // clamped to last char 'i'
	testkit.press(&k, "'a")
	testing.expect_value(t, k.e.current.view.cursor, 0)

	// Invalid mark register reports error.
	testkit.press(&k, "m1")
	testing.expect(t, k.e.message.error, "m1 should fail")
	testkit.press(&k, "'1")
	testing.expect(t, k.e.message.error, "'1 should fail")

	// Close doc_a while doc_b is current, then verify mark 'a' reports closed doc.
	editor.show(&k.e, doc_b)
	close_document(&k.e, doc_a)
	testkit.press(&k, "'a")
	testing.expect(t, k.e.message.error, "closed doc mark 'a should fail")
	testkit.press(&k, "`a")
	testing.expect(t, k.e.message.error, "closed doc mark `a should fail")
}

@(test)
jump_list_records_and_navigates :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "vim-jumps")
	defer testkit.discard(dir)
	testkit.write(t, dir, "one.txt", "zero\none\ntwo\nthree\nfour\n")
	testkit.write(t, dir, "two.txt", "alpha\nbeta\ngamma\n")

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.open(&k, strings.concatenate({dir, "/one.txt"}, context.temp_allocator))
	doc_one := k.e.current

	// Jumps: 0 -> G (19) -> gg (0) -> /three (13) -> ?one (5)
	testkit.press(&k, "G")
	testing.expect_value(t, k.e.current.view.cursor, 19)
	testkit.press(&k, "gg")
	testing.expect_value(t, k.e.current.view.cursor, 0)
	testkit.press(&k, "/three\r")
	testing.expect_value(t, k.e.current.view.cursor, 13)
	testkit.press(&k, "?one\r")
	testing.expect_value(t, k.e.current.view.cursor, 5)

	// Ctrl-o walks back: 13 -> 0 -> 19 -> 0.
	testkit.press(&k, "\x0f")
	testing.expect_value(t, k.e.current.view.cursor, 13)
	testkit.press(&k, "\x0f")
	testing.expect_value(t, k.e.current.view.cursor, 0)
	testkit.press(&k, "\x0f")
	testing.expect_value(t, k.e.current.view.cursor, 19)
	testkit.press(&k, "\x0f")
	testing.expect_value(t, k.e.current.view.cursor, 0)

	// Ctrl-i (Tab and CSI-u) walks forward: 19 -> 0 -> 13 -> 5.
	testkit.press(&k, "\t")
	testing.expect_value(t, k.e.current.view.cursor, 19)
	testkit.press(&k, "\x1b[105;5u")
	testing.expect_value(t, k.e.current.view.cursor, 0)
	testkit.press(&k, "\t")
	testing.expect_value(t, k.e.current.view.cursor, 13)
	testkit.press(&k, "\x1b[105;5u")
	testing.expect_value(t, k.e.current.view.cursor, 5)

	// Cross-document jump via open + Ctrl-^ + closed doc skipping.
	testkit.open(&k, strings.concatenate({dir, "/two.txt"}, context.temp_allocator))
	doc_two := k.e.current
	testkit.press(&k, "G") // jumps inside doc_two
	testkit.press(&k, "\x1e") // Ctrl-^ back to doc_one
	testing.expect_value(t, k.e.current, doc_one)

	// Close doc_two, then Ctrl-o skips doc_two safely and lands in doc_one.
	close_document(&k.e, doc_two)
	testkit.press(&k, "\x0f")
	testing.expect_value(t, k.e.current, doc_one)
	testing.expect_value(t, k.e.current.view.cursor, 13)
	testkit.press(&k, "\t")
	testing.expect_value(t, k.e.current.view.cursor, 5)

	// n, N, * and - also record jumps.
	testkit.press(&k, "gg")
	testkit.put(&k, "foo bar foo baz foo\n")
	testkit.press(&k, "*nnN") // 0 -> 8 -> 16 -> 0 -> 16
	testing.expect_value(t, k.e.current.view.cursor, 16)
	testkit.press(&k, "\x0f")
	testing.expect_value(t, k.e.current.view.cursor, 0)
	testkit.press(&k, "\x0f")
	testing.expect_value(t, k.e.current.view.cursor, 16)
	testkit.press(&k, "-")
	testing.expect(t, k.e.current != doc_one, "- opens parent directory")
	testkit.press(&k, "\x0f")
	testing.expect_value(t, k.e.current, doc_one)
	testing.expect_value(t, k.e.current.view.cursor, 16)

	// Bounded jump list: >100 jumps should stay capped and still work.
	testkit.put(&k, "zero\none\ntwo\nthree\nfour\n")
	for _ in 0 ..< 120 {
		testkit.press(&k, "Ggg")
	}
	testing.expect(t, len(k.features.vim.jumps) <= 100, "jump list capped at 100")
	testkit.press(&k, "\x0f")
	testing.expect_value(t, k.e.current.view.cursor, 19)
}

@(test)
macros_record_replay_count_and_recursion :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	// @@ before any macro fails cleanly.
	testkit.press(&k, "@@")
	testing.expect(t, k.e.message.error, "@@ with no prior macro should fail")

	testkit.put(&k, "a\nb\nc\nd\ne\n")
	// Record macro 'a': insert '-' at start of line, move down, stop with q (not saved).
	testkit.press(&k, "qaI-\ejq")
	testing.expect_value(t, testkit.text(&k), "-a\nb\nc\nd\ne\n")

	// Replay once, then with count 2, then @@.
	testkit.press(&k, "@a")
	testing.expect_value(t, testkit.text(&k), "-a\n-b\nc\nd\ne\n")
	testkit.press(&k, "2@a")
	testing.expect_value(t, testkit.text(&k), "-a\n-b\n-c\n-d\ne\n")
	testkit.press(&k, "@@")
	testing.expect_value(t, testkit.text(&k), "-a\n-b\n-c\n-d\n-e\n")

	// Record a macro with a paste payload and an unstopped recording to verify ASan cleanup.
	testkit.press(&k, "qb\x1b[200~ok\x1b[201~")
	// Unfinished recording still active; stop via q and also start another unstopped one before teardown.
	testkit.press(&k, "q")

	// Self-recursive macro must fail loudly at depth limit instead of hanging.
	testkit.put(&k, "start\n")
	testkit.press(&k, "qcix\e@cq")
	testkit.press(&k, "@c")
	testing.expect(t, k.e.message.error, "recursive macro should fail loudly")
	testing.expect(t, strings.contains(k.e.message.text, "recursion"), "error mentions recursion")
}

@(test)
auto_indent_preserves_indentation :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.put(&k, "\tone\n")
	testkit.press(&k, "A\rtwo\e")
	testing.expect_value(t, testkit.text(&k), "\tone\n\ttwo\n")

	testkit.put(&k, "    one\n")
	testkit.press(&k, "otwo\e")
	testing.expect_value(t, testkit.text(&k), "    one\n    two\n")

	testkit.put(&k, "    one\n")
	testkit.press(&k, "Ozero\e")
	testing.expect_value(t, testkit.text(&k), "    zero\n    one\n")
}

@(private)
Edit_Case :: struct {
	before, keys, after: string,
	cursor:              int,
}

// check_edits presses each case's keys, then one u, which must undo them all.
@(private)
check_edits :: proc(t: ^testing.T, cases: []Edit_Case, loc := #caller_location) {
	for c in cases {
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		testkit.put(&k, c.before)
		testkit.press(&k, c.keys)
		testing.expectf(t, testkit.text(&k) == c.after, "%q + %q: %q, not %q", c.before, c.keys, testkit.text(&k), c.after, loc = loc)
		at := k.e.current.view.cursor
		testing.expectf(t, at == c.cursor, "%q + %q: cursor %d, not %d", c.before, c.keys, at, c.cursor, loc = loc)
		testing.expectf(t, k.e.mode == "NORMAL", "%q + %q: left in %s", c.before, c.keys, k.e.mode, loc = loc)
		if c.after == c.before do continue
		testkit.press(&k, "u")
		testing.expectf(t, testkit.text(&k) == c.before, "%q + %q: one u gives %q", c.before, c.keys, testkit.text(&k), loc = loc)
	}
}

// Text and cursor are what Neovim's own gc does, except that blank lines stay
// blank.
@(test)
comments_toggle_as_one_step :: proc(t: ^testing.T) {
	check_edits(t, {
		{"a\n  b\n\nc\n", "lgcc", "// a\n  b\n\nc\n", 0},
		{"    abc\n", "5lgcc", "    // abc\n", 4},
		{"  // abc\n", "4lgcc", "  abc\n", 2},
		{"  //abc\n", "gcc", "  abc\n", 0},
		{"//\n", "gcc", "\n", 0},
		{"a\nb\nc\n", "2gcc", "// a\n// b\nc\n", 0},
		{"a\nb", "9gcc", "// a\n// b", 0},
		{"  a\n    b\n\n  c\n", "Vjjjgc", "  // a\n  //   b\n\n  // c\n", 0},
		{"  // a\n  //b\n", "jVkgc", "  a\n  b\n", 0},
		{"a\nb\nc\n", "Vgc", "// a\nb\nc\n", 0},
		{"a\nb\nc\n", "Vjgc", "// a\n// b\nc\n", 0},
		{"  // a\n\n  b\n", "Vjjgc", "  // // a\n\n  // b\n", 0},
		{"\ta\n\t\tb\n", "vjgc", "\t// a\n\t// \tb\n", 0},
		{"ab\ncd\n", "\x16jgc", "// ab\n// cd\n", 0},
		{"a\r\n\r\n", "2gcc", "// a\r\n\r\n", 0},
		// Nothing to comment, and an operator that gives gc up.
		{"", "gcc", "", 0},
		{"\n  \n", "Vjgc", "\n  \n", 0},
		{"a b\n", "dgcw", "a b\n", 2},
		{"a b\n", "gcw", "a b\n", 0},
	})

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.put(&k, "a\nb\nc\n")
	testkit.press(&k, "gccj.")
	testing.expect_value(t, testkit.text(&k), "// a\n// b\nc\n")
	testkit.press(&k, "ggVGgcgv")
	testing.expect_value(t, testkit.text(&k), "// // a\n// // b\n// c\n")

	// Too much for one key press is refused, not done in part.
	many := strings.repeat("x\n", 3000, context.temp_allocator)
	testkit.put(&k, many)
	testkit.press(&k, "VGgc")
	testing.expect(t, k.e.message.error, "3000 lines are refused")
	testing.expect(t, testkit.text(&k) == many, "and stay as they were")
	blank := strings.concatenate({strings.repeat(" ", 1 << 19, context.temp_allocator), "x\n"}, context.temp_allocator)
	testkit.put(&k, blank)
	testkit.press(&k, "gcc")
	testing.expect(t, k.e.message.error, "endless indentation is refused")
	testing.expect(t, testkit.text(&k) == blank, "and stays as it was")
}

@(test)
comments_follow_the_file_name :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "vim-comments")
	defer testkit.discard(dir)
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	for c in ([][2]string {
		{"a.py", "# x\n"}, {"a.sh", "# x\n"}, {"a.bash", "# x\n"}, {"a.zsh", "# x\n"}, {"a.nix", "# x\n"},
		{"a.toml", "# x\n"}, {"a.yaml", "# x\n"}, {"a.yml", "# x\n"},
		{"a.lua", "-- x\n"}, {"a.sql", "-- x\n"}, {"a.hs", "-- x\n"},
		{"a.odin", "// x\n"}, {"a.rs", "// x\n"}, {"plain", "// x\n"},
	}) {
		testkit.write(t, dir, c[0], "x\n")
		testkit.open(&k, strings.concatenate({dir, "/", c[0]}, context.temp_allocator))
		testkit.press(&k, "gcc")
		testing.expect_value(t, testkit.text(&k), c[1])
		testkit.press(&k, "gcc")
		testing.expect_value(t, testkit.text(&k), "x\n")
	}
}

// Text and cursor are what Neovim does with the same keys.
@(test)
blocks_change_as_one_step :: proc(t: ^testing.T) {
	check_edits(t, {
		{"abcd\nefgh\nijkl\n", "l\x16jld", "ad\neh\nijkl\n", 1},
		{"abcd\nefgh\nijkl\n", "jll\x16khx", "ad\neh\nijkl\n", 1},
		{"abcd\ne\nijkl\n", "l\x16jjld", "ad\ne\nil\n", 1},
		{"abcdef\nab\nabcdef\n", "lll\x16jjd", "abcef\nab\nabcef\n", 3},
		{"abcd\nef\nijkl\n", "l\x16jj$d", "a\ne\ni\n", 0},
		{"漢b\nabcd\n", "\x16jd", "b\ncd\n", 0},
		{"abcd\nefgh\n", "lvj\x16d", "acd\negh\n", 1},
		{"abcd\nefgh\n", "l\x16vjd", "agh\n", 1},
		{"abcd\n", "l\x16\x16x", "acd\n", 1},
		{"abcd\nefgh", "ll\x16j\x1b[3~", "abd\nefh", 2},
		{"\n\n", "\x16jd", "\n\n", 0},
		{"", "\x16d", "", 0},
		// I, and what makes it an insert like any other.
		{"abcd\nefgh\nijkl\n", "l\x16jjIXY\e", "aXYbcd\neXYfgh\niXYjkl\n", 1},
		{"abcd\nefgh\n", "ll\x16jhIXY\e", "aXYbcd\neXYfgh\n", 1},
		{"abcd\ne\nijkl\n", "l\x16jjIXY\e", "aXYbcd\neXY\niXYjkl\n", 1},
		{"abcdef\nef\nabcdef\n", "lll\x16jjIX\e", "abcXdef\nef\nabcXdef\n", 3},
		{"ab\n\ncd\n", "\x16jjIX\e", "Xab\nX\nXcd\n", 0},
		{"abcd\n", "l\x16lIXY\e", "aXYbcd\n", 1},
		{"abcd\nefgh\n", "l\x16jIx y\x17z\e", "ax zbcd\nex zfgh\n", 1},
		{"abcd\nefgh\n", "l\x16jIab\x17c\e", "cbcd\nefgh\n", 0}, // Ctrl-w took the a before it, too
		{"abcd\nefgh\n", "\x16jlIX\x7fY\e", "Yabcd\nYefgh\n", 0},
		{"abcd\nefgh\n", "l\x16jI\e", "abcd\nefgh\n", 0},
		{"abcd\nefgh\n", "l\x16jIX\rY\e", "aX\nYbcd\nefgh\n", 3},
		{"abcd\nefgh\n", "ll\x16jI\x7fXY\e", "aXYcd\nefgh\n", 2},
		{"漢b\nabcd\n", "l\x16jI漢\e", "漢漢b\nab漢cd\n", 3},
	})

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.put(&k, "abcd\ne\nijkl\n")
	testkit.press(&k, "l\x16")
	testing.expect_value(t, k.e.mode, "V-BLOCK")
	testkit.press(&k, "jjl")
	// The rectangle is shown, and only on lines that reach it.
	spans := layer(k.e.current, "block")
	testing.expect_value(t, len(spans), 2)
	if len(spans) == 2 {
		testing.expect_value(t, [2]int{spans[0].start, spans[0].end}, [2]int{1, 3})
		testing.expect_value(t, [2]int{spans[1].start, spans[1].end}, [2]int{8, 10})
	}
	testkit.press(&k, "\"+y")
	testing.expect_value(t, string(k.e.clipboard[:]), "bc\n\njk")
	testing.expect_value(t, k.e.current.view.cursor, 1)
	testing.expect_value(t, k.e.mode, "NORMAL")
	testing.expect_value(t, len(layer(k.e.current, "block")), 0)
	testing.expect_value(t, testkit.text(&k), "abcd\ne\nijkl\n")

	// d keeps what it deletes, too, and . does it again.
	testkit.put(&k, "abcd\nefgh\n")
	testkit.press(&k, "l\x16jdGp")
	testing.expect_value(t, testkit.text(&k), "acd\negb\nfh\n")
	testkit.put(&k, "abcd\nefgh\n")
	testkit.press(&k, "l\x16jd.")
	testing.expect_value(t, testkit.text(&k), "ad\neh\n")
	testkit.put(&k, "abcd\nefgh\nijkl\nmnop\n")
	testkit.press(&k, "l\x16jIX\ejj.")
	testing.expect_value(t, testkit.text(&k), "aXbcd\neXfgh\niXjkl\nmXnop\n")

	// What is not there for blocks says so and changes nothing.
	for key in ([]string{"c", "s", ">", "<", "~", "p", "rx"}) {
		testkit.put(&k, "abcd\nefgh\n")
		testkit.press(&k, "l\x16jl")
		testkit.press(&k, key)
		testing.expectf(t, k.e.message.error, "%s on a block says nothing", key)
		testing.expect_value(t, testkit.text(&k), "abcd\nefgh\n")
		testkit.press(&k, "\e")
	}
}

@(private)
layer :: proc(d: ^editor.Document, name: string) -> []editor.Span {
	for l in d.layers do if l.name == name && l.version == d.version do return l.spans[:]
	return nil
}

@(test)
the_other_bracket_is_shown :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	expect :: proc(t: ^testing.T, k: ^testkit.Kit, at, first, second: int, loc := #caller_location) {
		editor.move(k.e.current, at)
		testkit.press(k, "\e") // settles
		spans := layer(k.e.current, "bracket")
		if first < 0 {
			testing.expect_value(t, len(spans), 0, loc)
			return
		}
		testing.expect_value(t, len(spans), 2, loc)
		if len(spans) != 2 do return
		testing.expect_value(t, spans[0], editor.Span{first, first + 1, k.e.theme.match}, loc)
		testing.expect_value(t, spans[1], editor.Span{second, second + 1, k.e.theme.match}, loc)
	}
	testkit.put(&k, "f(a[(1)], {\n  x\n}) ) <b>\n")
	expect(t, &k, 1, 1, 17)
	expect(t, &k, 17, 1, 17)
	expect(t, &k, 3, 3, 7)
	expect(t, &k, 7, 3, 7)
	expect(t, &k, 4, 4, 6)
	expect(t, &k, 10, 10, 16)
	expect(t, &k, 16, 10, 16)
	expect(t, &k, 0, -1, -1)
	expect(t, &k, 19, -1, -1) // closes nothing
	expect(t, &k, 21, -1, -1) // < is no bracket here

	// An edit moves the pair along, and another document takes it away.
	testkit.press(&k, "0ggix\e")
	expect(t, &k, 2, 2, 18)
	first := k.e.current
	editor.new_scratch(&k.e, "", {}, nil, nil)
	testkit.press(&k, "\e")
	testing.expect_value(t, len(layer(first, "bracket")), 0)
	expect(t, &k, 0, -1, -1)

	// The search ends 8192 bytes away, in both directions.
	for gap in ([]int{8191, 8192}) {
		testkit.put(&k, strings.concatenate({"(", strings.repeat("x", gap, context.temp_allocator), ")"}, context.temp_allocator))
		far := gap + 1
		expect(t, &k, 0, 0 if far <= 8192 else -1, far)
		expect(t, &k, far, 0 if far <= 8192 else -1, far)
	}
}

@(test)
the_mouse_clicks_and_scrolls :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k, 12, 20) // 10 rows of text, 4 columns of gutter
	defer testkit.stop(&k)
	click :: proc(t: ^testing.T, k: ^testkit.Kit, keys: string, cursor: int, loc := #caller_location) {
		editor.draw(&k.e)
		testkit.press(k, keys)
		testing.expect_value(t, k.e.current.view.cursor, cursor, loc)
	}
	d := k.e.current
	// Row 1 and 2 hold one wrapped line, row 3 starts with a tab, row 4 is wide.
	testkit.put(&k, "abc\n0123456789abcdefXYZ\n\tx\n漢字\n")
	click(t, &k, "\x1b[<0;6;1M", 1)
	click(t, &k, "\x1b[<0;6;1m", 1) // the release does nothing
	click(t, &k, "\x1b[<0;2;1M", 0) // gutter
	click(t, &k, "\x1b[<0;19;1M", 2) // right of the text
	click(t, &k, "\x1b[<0;20;2M", 19) // last column
	click(t, &k, "\x1b[<0;6;3M", 21) // the wrapped part
	click(t, &k, "\x1b[<0;9;4M", 24) // inside the tab
	click(t, &k, "\x1b[<0;13;4M", 25)
	click(t, &k, "\x1b[<0;6;5M", 27) // second half of a wide character
	click(t, &k, "\x1b[<0;7;5M", 30)
	click(t, &k, "\x1b[<0;5;9M", 27) // below the text
	click(t, &k, "\x1b[<0;5;11M", 27) // the status line is no text
	click(t, &k, "\x1b[<0;5;99M", 27)

	// A click ends a selection and gives up a command half typed.
	click(t, &k, "ggvl\x1b[<0;7;1M", 2)
	testing.expect_value(t, k.e.mode, "NORMAL")
	testing.expect_value(t, d.view.selection, [2]int{})
	click(t, &k, "d\x1b[<0;5;1Ml", 1)
	testing.expect_value(t, testkit.text(&k), "abc\n0123456789abcdefXYZ\n\tx\n漢字\n")
	testkit.press(&k, "x.")
	testing.expect_value(t, testkit.text(&k), "a\n0123456789abcdefXYZ\n\tx\n漢字\n")

	// In insert mode typing goes on where the click was, as its own undo step.
	testkit.put(&k, "one\ntwo\n")
	click(t, &k, "iA\x1b[<0;8;2MB\e", 8)
	testing.expect_value(t, testkit.text(&k), "Aone\ntwoB\n")
	testkit.press(&k, "u")
	testing.expect_value(t, testkit.text(&k), "Aone\ntwo\n")
	// It also ends a block insert.
	testkit.put(&k, "one\ntwo\n")
	click(t, &k, "\x16jIA\x1b[<0;6;1M\e", 0)
	testing.expect_value(t, testkit.text(&k), "Aone\ntwo\n")

	testkit.put(&k, strings.repeat("line\n", 50, context.temp_allocator))
	click(t, &k, "\x1b[<65;1;1M", 15)
	testing.expect_value(t, d.view.top, 15)
	click(t, &k, "\x1b[<65;1;1M", 30)
	click(t, &k, "\x1b[<0;6;2M", 36) // counted from the scrolled top
	click(t, &k, "\x1b[<64;1;1M", 21)
	testing.expect_value(t, d.view.top, 15)

	// In a split the click also chooses the pane.
	testkit.stop(&k)
	k = {}
	testkit.start(&k, 12, 41)
	testkit.put(&k, "abc\ndef\n")
	testkit.press(&k, ":vsplit\r")
	right := k.e.active_pane
	testkit.press(&k, "v")
	click(t, &k, "\x1b[<0;6;2M", 5)
	testing.expect(t, k.e.active_pane != right, "the left pane is active")
	testing.expect_value(t, k.e.mode, "NORMAL")
	testing.expect_value(t, right.pane.view.selection, [2]int{})
	click(t, &k, "\x1b[<0;21;1M", 5) // the border
	testing.expect(t, k.e.active_pane != right, "the border chooses nothing")
	click(t, &k, "\x1b[<0;27;1M", 1)
	testing.expect_value(t, k.e.active_pane, right)
}

@(test)
named_registers_store_append_and_paste :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.put(&k, "alpha\nbeta\ngamma\n")
	// Yank line 1 into "a, line 2 into "b, append line 3 into "A.
	testkit.press(&k, "\"ayyj\"byyj\"Ayy")
	// Paste "b then "a at bottom.
	testkit.press(&k, "\"bp\"ap")
	testing.expect_value(t, testkit.text(&k), "alpha\nbeta\ngamma\nbeta\nalpha\ngamma\n")

	// Characterwise yank + append + visual paste from "c.
	testkit.put(&k, "foo bar baz")
	testkit.press(&k, "\"cyw$b\"Cyw0ve\"cp")
	testing.expect_value(t, testkit.text(&k), "foo baz bar baz")
}

@(test)
structural_type_control_incremental_selection_and_smart_indent :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	// ac/ic on struct and ]c/[c jumps.
	src := "Point :: struct {\n    x: int,\n    y: int,\n}\nColor :: enum {\n    Red,\n}\n"
	testkit.put(&k, src)
	testkit.press(&k, "jdi" + "c")
	testing.expect_value(t, testkit.text(&k), "Point :: struct {\n}\nColor :: enum {\n    Red,\n}\n")

	testkit.put(&k, src)
	testkit.press(&k, "]c")
	testing.expect_value(t, rope.line_of(k.e.current.text, k.e.current.view.cursor), 4)
	testkit.press(&k, "[c")
	testing.expect_value(t, rope.line_of(k.e.current.text, k.e.current.view.cursor), 0)

	// ao/io on control block (if).
	ctrl := "fn main() {\n    if ok {\n        work()\n    }\n    done()\n}\n"
	testkit.put(&k, ctrl)
	testkit.press(&k, "2jdao")
	testing.expect_value(t, testkit.text(&k), "fn main() {\n    done()\n}\n")

	// Incremental selection in Visual mode (+ expands, - shrinks).
	testkit.put(&k, "foo(bar(alpha, beta))")
	// Put cursor on 'a' of alpha (col 8), enter visual mode, expand twice, shrink once.
	testkit.press(&k, "08lv+")
	// First expand: word "alpha".
	sel1 := k.e.current.view.selection
	testing.expect_value(t, testkit.text(&k)[sel1[0]:sel1[1]], "alpha")
	testkit.press(&k, "+")
	sel2 := k.e.current.view.selection
	testing.expect(t, sel2[1] - sel2[0] > sel1[1] - sel1[0], "second + expands further")
	testkit.press(&k, "-")
	testing.expect_value(t, k.e.current.view.selection, sel1)
	testkit.press(&k, "\x1b")

	// Smart block indent on Enter after '{' and auto-dedent on '}'.
	testkit.press(&k, ":set expandtab on\r:set tab-width 4\r")
	testkit.put(&k, "if true {")
	testkit.press(&k, "A\rbody()\r}\x1b")
	testing.expect_value(t, testkit.text(&k), "if true {\n    body()\n}\n")
}
