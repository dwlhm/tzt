package vim_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import "tzt:editor"
import "tzt:testkit"

// typing starts a snippet at the end of text, in Insert mode.
@(private = "file")
typing :: proc(k: ^testkit.Kit, text, body: string) {
	testkit.put(k, text)
	testkit.press(k, "A")
	editor.run(&k.e, "snippet-insert", body)
	k.e.keyboard.settle(&k.e, k.e.keyboard.data) // as after the key that ran it
}

// Grammar: the text a snippet types, with | where the cursor is and [] around
// a default that typing replaces.
@(test)
snippets_are_read_as_the_protocol_says :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	for c in ([][2]string{
		{"plain", "plain|"},
		{"f($1)", "f(|)"},
		{"f(${1})$0;", "f(|);"},
		{"f(${1:x})", "f([x])"},
		{"$2 $1", " |"},
		{"a$0b", "a|b"},
		{"${0:all}", "[all]"},
		{"${1:a ${2:b} c}", "[a b c]"},
		{"${1|one,two|}", "[one]"},
		{"${1|a\\,b,c\\|d|}", "[a,b]"},
		{"$1 ${1:x} $1", "x [x] x"},
		{"${1:x$1}", "[x]"},
		{"${1:$2} ${2:$1}", "| "},
		// Escapes, and what is no snippet.
		{"\\$1 \\} \\\\ \\n", "$1 } \\ \\n|"},
		{"$ $$ $- ${ ${} ${-}", "$ $$ $- ${ ${} ${-}|"},
		{"${1:never", "${1:never|"},
		{"${1:a ${2:b}", "${1:a [b]"},
		{"${1|a,b", "${1|a,b|"},
		{"{ } a}", "{ } a}|"},
		// Variables: known, unknown, and with a default.
		{"$TM_LINE_NUMBER:$TM_LINE_INDEX", "1:0|"},
		{"<$NOPE>${NOPE}${NOPE:else $1}", "<>else |"},
		{"${TM_FILENAME:none}", "none|"},
		{"${TM_LINE_NUMBER:none}", "1|"},
		{"$TM_SELECTED_TEXT.", ".|"},
		// Transformations are read, and not done.
		{"${1/(.*)/${1:/upcase}/g}x", "|x"},
		{"${TM_LINE_NUMBER/1/2/}x", "1x|"},
		{"${1/a/b", "${1/a/b|"},
	}) {
		typing(&k, "\n", c[0])
		d := k.e.current
		text := strings.trim_suffix(testkit.text(&k), "\n")
		at := d.view.cursor
		got := fmt.tprintf("%s|%s", text[:at], text[at:])
		if s := d.view.selection; s[1] > s[0] do got = fmt.tprintf("%s[%s]%s", text[:s[0]], text[s[0]:s[1]], text[s[1]:])
		testing.expectf(t, got == c[1], "%q: %q, not %q", c[0], got, c[1])
		testkit.press(&k, "\e")
	}
}

@(test)
snippets_are_filled_in :: proc(t: ^testing.T) {
	for c in ([][4]string{
		// text, snippet, keys, text after
		{"\n", "f(${1:a}, ${2:b})$0;", "x\ty\t!\e", "f(x, y)!;\n"},
		{"\n", "f(${1:a}, ${2:b})", "\ty\t!\e", "f(a, y)!\n"},
		{"\n", "f(${1:a}, ${2:b})", "xy\t\x1b[Zz\e", "f(z, b)\n"}, // Shift-Tab
		{"\n", "f(${1:a}, ${2:b})", "\x1b[Z\x1b[Zz\e", "f(z, b)\n"},
		{"\n", "f(${1:abc})", "\x7f\e", "f()\n"},
		{"\n", "f(${1:abc})", "\x1b[D-\e", "f(ab-c)\n"}, // a move keeps the default
		{"\n", "f(${1:abc})", "\x1b[200~p\rq\x1b[201~\e", "f(p\nq)\n"},
		{"\n", "f(${1:abc})", "g(1)\t;\e", "f(g(1));\n"},
		{"\n", "$1$2$3", "a\tb\tc\t.\e", "abc.\n"},
		// Mirrors.
		{"\n", "<$1></$1>", "div\t!\e", "<div></div>!\n"},
		{"\n", "$1 = ${1:x} + $1", "ab\x7f\t.\e", "a = a + a.\n"},
		{"\n", "for (${1:i} = 0; $1 < ${2:n}; $1++) {\n\t$0\n}", "k\tmax\tx\e", "for (k = 0; k < max; k++) {\n\tx\n}\n"},
		{"\n", "${1:x}\n$1$1", "漢字\e", "漢字\n漢字漢字\n"},
		// Defaults in defaults: gone with what they are in, or on their own.
		{"\n", "${1:a ${2:b} c} $2", "z\t!\e", "z b!\n"},
		{"\n", "${1:a ${2:b} c} $1", "\tz\t!\e", "a z c a z c!\n"},
		// The snippet fits in where it goes.
		{"\tif x {\n", "\n\t$1\n}", "y\e", "\tif x {\n\t\ty\n\t}\n"},
		{"", "a {\n\t$0\n}", "y\e", "a {\n\ty\n}\n"},
		// Tab is Tab again once it is done.
		{"\n", "f($1)", "x\t\t.\e", "f(x)\t.\n"},
		{"\n", "f($1) $2", "x\e0i\t\e", "\tf(x) \n"},
		// Choices.
		{"\n", "${1|one,two,three|};$0", "\x1b[B\t.\e", "two;.\n"},
		{"\n", "${1|one,two,three|};$0", "\x0e\x0e\x10\r!\e", "two!;\n"},
		{"\n", "${1|one,two,three|};$0", "\x1b[A\x1b[Bx\e", "x;\n"},
		{"\n", "${1|one,two|} $1", "\x0e\e", "two two\n"},
	}) {
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		typing(&k, c[0], c[1])
		testkit.press(&k, c[2])
		testing.expectf(t, testkit.text(&k) == c[3], "%q + %q: %q, not %q", c[1], c[2], testkit.text(&k), c[3])
		testing.expectf(t, !k.e.popup.active, "%q + %q: the choices stay", c[1], c[2])
		testkit.press(&k, "u")
		// A second insert and a move are steps of their own, as ever.
		if c[2] == "x\e0i\t\e" || c[2] == "\x1b[D-\e" do testkit.press(&k, "u")
		testing.expectf(t, testkit.text(&k) == c[0], "%q + %q: undone to %q", c[1], c[2], testkit.text(&k))
	}
}

@(test)
an_edit_outside_ends_a_snippet :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	// A key typed before it, and then Tab is Tab.
	typing(&k, "\n", "f($1, $2) $1")
	testkit.press(&k, "a\x1b[H-\t.\e")
	testing.expect_value(t, testkit.text(&k), "-\t.f(a, ) a\n")
	// The cursor may look around: Tab goes on.
	typing(&k, "\n", "f($1, $2)")
	testkit.press(&k, "a\x1b[H\tb\e")
	testing.expect_value(t, testkit.text(&k), "f(a, b)\n")
	// Somebody else changes the text.
	typing(&k, "\n", "f($1, $2)")
	editor.insert(&k.e, 0, 0, "new ")
	testkit.press(&k, "\t\e")
	testing.expect_value(t, testkit.text(&k), "new \tf(, )\n")
	// Another document.
	typing(&k, "\n", "f(${1:abc}, $2)")
	d := k.e.current
	other := editor.new_scratch(&k.e, "", {}, nil, transmute([]u8)string("x\n"))
	testkit.press(&k, "\t\e")
	testing.expect_value(t, testkit.text(&k), "\tx\n")
	testing.expect_value(t, other.view.selection, [2]int{})
	editor.show(&k.e, d)
	testing.expect_value(t, testkit.text(&k), "f(abc, )\n")
	testkit.press(&k, "\e\e")

	testkit.put(&k, "x\n")
	editor.run(&k.e, "snippet-insert", "$1")
	testing.expect(t, k.e.message.error, "Normal mode has no snippets")
	testing.expect_value(t, testkit.text(&k), "x\n")
}

@(test)
bad_and_huge_snippets_take_no_time :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	many :: proc(part: string, count: int) -> string {
		return strings.repeat(part, count, context.temp_allocator)
	}
	began := time.tick_now()
	for body in ([]string{
		many("${1:", 10_000), many("${1:a", 40), many("$1", 30_000), many("${1:x} ", 5_000), many("${1/{", 10_000),
		strings.concatenate({many("${1:", 100), "x", many("}", 100)}, context.temp_allocator),
		strings.concatenate({"${1:$2$2$2$2}${2:$3$3$3$3}${3:$4$4$4$4}${4:$5$5$5$5}${5:xxxx}"}, context.temp_allocator),
	}) {
		typing(&k, "\n", body)
		testkit.press(&k, "ab\t\e")
	}
	testing.expectf(t, time.tick_since(began) < 5 * time.Second, "%v", time.tick_since(began)) // a debug build with checks
	testkit.put(&k, "\n")
	testkit.press(&k, "i")
	editor.run(&k.e, "snippet-insert", many("x", 65 * 1024))
	testing.expect(t, k.e.message.error)
	testing.expect_value(t, testkit.text(&k), "\n")
}
