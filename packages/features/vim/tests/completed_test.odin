package vim_tests

// Completion and snippets together with the mouse, . and macros.

import "core:fmt"
import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

@(private = "file")
popup :: proc(k: ^testkit.Kit) -> bool {return k.e.popup.active}

// completing types fo in the empty second line, and waits for the choices.
@(private = "file")
completing :: proc(t: ^testing.T, k: ^testkit.Kit) {
	testkit.start(k)
	testkit.put(k, "foobar\n\nkeep one\nkeep two\nkeep three\n")
	testkit.row(k, 0)
	testkit.press(k, "jifo")
	testing.expect(t, testkit.wait_until(k, popup), "popup")
}

@(test)
a_click_leaves_the_completion_behind :: proc(t: ^testing.T) {
	k: testkit.Kit
	completing(t, &k)
	defer testkit.stop(&k)
	testkit.press(&k, "\x1b[<0;30;4M")
	testing.expect(t, !k.e.popup.active)
	testing.expect_value(t, testkit.text(&k), "foobar\nfo\nkeep one\nkeep two\nkeep three\n")
	testkit.press(&k, "\t") // Tab is Tab there
	testing.expect_value(t, testkit.text(&k), "foobar\nfo\nkeep one\nkeep two\t\nkeep three\n")
}

@(test)
the_wheel_leaves_the_completion_behind :: proc(t: ^testing.T) {
	for c in ([][2]string{{"\r", "\n"}, {"\t", "\t"}}) {
		k: testkit.Kit
		completing(t, &k)
		defer testkit.stop(&k)
		testkit.press(&k, "\x1b[<65;3;4M")
		testing.expect(t, !k.e.popup.active)
		at, before := k.e.current.view.cursor, testkit.text(&k)
		testing.expect_value(t, before, "foobar\nfo\nkeep one\nkeep two\nkeep three\n")
		testkit.press(&k, c[0])
		testing.expect_value(t, testkit.text(&k), strings.concatenate({before[:at], c[1], before[at:]}, context.temp_allocator))
	}
}

// The command itself must not trust that nobody moved the cursor.
@(test)
a_completion_is_for_the_word_it_was_offered_for :: proc(t: ^testing.T) {
	k: testkit.Kit
	completing(t, &k)
	defer testkit.stop(&k)
	before := testkit.text(&k)
	editor.move(k.e.current, len(before) - 1)
	editor.run(&k.e, "lsp-complete-accept")
	testing.expect_value(t, testkit.text(&k), before)
}

@(test)
a_click_leaves_the_default_of_a_snippet :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.put(&k, "\nother line\n")
	testkit.row(&k, 0)
	testkit.press(&k, "i")
	editor.run(&k.e, "snippet-insert", "f(${1:name}, $2)")
	gutter := strings.index(testkit.row(&k, 1), "other")
	testkit.press(&k, fmt.tprintf("\x1b[<0;%d;2M", gutter + len("ot") + 1))
	testkit.press(&k, "X")
	testing.expect_value(t, testkit.text(&k), "f(name, )\notXher line\n")
	testkit.press(&k, "\t") // the snippet is over
	testing.expect_value(t, testkit.text(&k), "f(name, )\notX\ther line\n")
}

@(test)
dot_and_macros_type_what_was_completed :: proc(t: ^testing.T) {
	WORDS :: "foobar foobaz\n"
	for c in ([][3]string{
		// typed until the popup comes, after that, the line that makes
		{"ofo", "\t\e", "foobar\n"},
		{"ofo", "\x1b[B\t\e", "foobaz\n"},
		{"ofo", "\x1b[B\r!\e", "foobaz!\n"},
		{"ofo", "\x0e\x0e\x10\t;\e", "foobaz;\n"},
		{"ox fo", "\t(1\e", "x foobar(1)\n"},
	}) {
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		testkit.put(&k, WORDS)
		testkit.press(&k, "qa")
		testkit.press(&k, c[0])
		testing.expect(t, testkit.wait_until(&k, popup), "popup")
		testkit.press(&k, c[1])
		testkit.press(&k, "q")
		want := strings.concatenate({WORDS, c[2]}, context.temp_allocator)
		testing.expectf(t, testkit.text(&k) == want, "%q: %q", c, testkit.text(&k))
		testkit.press(&k, "..")
		want = strings.concatenate({want, c[2], c[2]}, context.temp_allocator)
		testing.expectf(t, testkit.text(&k) == want, "%q and dots: %q", c, testkit.text(&k))
		testkit.press(&k, "u")
		testing.expectf(t, testkit.text(&k) == want[:len(want) - len(c[2])], "%q undone: %q", c, testkit.text(&k))
		// By now there are other words to choose from, which must not matter.
		testkit.press(&k, "ggdGifoaaa fooo\e@a")
		want = strings.concatenate({"foaaa fooo\n", c[2]}, context.temp_allocator)
		testing.expectf(t, testkit.text(&k) == want, "%q as a macro: %q", c, testkit.text(&k))
		testkit.press(&k, ".") // the last change of the macro
		want = strings.concatenate({want, c[2]}, context.temp_allocator)
		testing.expectf(t, testkit.text(&k) == want, "%q as a macro and a dot: %q", c, testkit.text(&k))
	}
}

@(test)
type_over_refuses_what_is_not_there :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.put(&k, "one\n")
	editor.run(&k.e, "type-over", "0 x")
	testing.expect(t, k.e.message.error, "only while typing")
	testkit.press(&k, "A")
	for arguments in ([]string{"", "x", "-1 x", "4 x"}) {
		k.e.message.error = false
		editor.run(&k.e, "type-over", arguments)
		testing.expectf(t, k.e.message.error, "%q", arguments)
	}
	testing.expect_value(t, testkit.text(&k), "one\n")
	editor.run(&k.e, "type-over", "2  two words")
	testing.expect_value(t, testkit.text(&k), "o two words\n")
}
