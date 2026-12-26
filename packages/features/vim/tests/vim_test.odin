package vim_tests

import "core:strconv"
import "core:strings"
import "core:testing"
import "tzt:buffer"
import "tzt:editor"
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
