package vim_tests

// The clipboard of the system, and selecting with the mouse.

import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

// taken returns what the host would give the system, and takes it.
@(private = "file")
taken :: proc(k: ^testkit.Kit) -> string {
	text := strings.clone(string(k.e.clipboard[:]), context.temp_allocator)
	clear(&k.e.clipboard)
	return text
}

@(test)
what_is_copied_goes_to_the_system :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	for c in ([]struct {
		text, keys, want: string,
	} {
		{"one two\nthree\n", "yy", "one two\n"},
		{"one two\nthree", "jyy", "three\n"}, // the last line has no break, but is a line
		{"one two\nthree\n", "yw", "one "},
		{"one two\nthree\n", "vey", "one"},
		{"one two\nthree\n", "Vjy", "one two\nthree\n"},
		{"abc\ndef\n", "l\x16jy", "b\ne"},
		{"one two\nthree\n", "\"+yw", "one "},
		{"one two one\n", "\x0e\x0ey", "one\none"},
		// What is deleted, or has a name, does not take the place of what was copied.
		{"one two\nthree\n", "dd", ""},
		{"one two\nthree\n", "xD", ""},
		{"one two\nthree\n", "cwX\e", ""},
		{"one two\nthree\n", "vd", ""},
		{"abc\ndef\n", "l\x16jd", ""},
		{"one two\nthree\n", "\"ayy", ""},
		{"one two\nthree\n", "\"+dw", "one "},
	}) {
		testkit.put(&k, c.text)
		clear(&k.e.clipboard)
		testkit.press(&k, c.keys)
		testing.expectf(t, string(k.e.clipboard[:]) == c.want, "%q: %q was copied, not %q", c.keys, string(k.e.clipboard[:]), c.want)
		testkit.press(&k, "\e")
	}
}

@(test)
the_clipboard_is_pasted_when_it_comes :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	for c in ([]struct {
		text, keys, clip, want: string,
	} {
		{"ab\n", "\"+p", "XY", "aXYb\n"},
		{"ab\n", "\"+P", "XY", "XYab\n"},
		{"ab\n", "3\"+p", "X", "aXXXb\n"},
		{"ab\ncd\n", "\"+p", "X\n", "ab\nX\ncd\n"},
		{"ab\n", "\"+p", "X\r\nY\r\n", "ab\nX\nY\n"},
		{"ab cd\n", "ve\"+p", "XY", "XY cd\n"},
		{"ab\ncd\n", "V\"+p", "XY\n", "XY\ncd\n"},
		// What is typed meanwhile comes after it.
		{"ab\n", "\"+pxx", "XY", "aX\n"},
		// It is its own register: p still has what was copied here.
		{"ab\n", "yl\"+pp", "XY", "aXYab\n"},
		{"ab\n", "\"+pu", "XY", "ab\n"},
	}) {
		testkit.put(&k, c.text)
		testkit.press(&k, c.keys)
		testing.expectf(t, k.e.clipboard_read.wanted, "%q asks for it", c.keys)
		editor.clipboard_came(&k.e, c.clip)
		testing.expectf(t, testkit.text(&k) == c.want, "%q gives %q and not %q", c.keys, testkit.text(&k), c.want)
		testing.expect(t, !k.e.hold.active)
		testing.expect_value(t, k.e.mode, editor.NORMAL)
	}

	// The dot asks again, also for a selection.
	testkit.put(&k, "ab\n")
	testkit.press(&k, "\"+p")
	editor.clipboard_came(&k.e, "X")
	testkit.press(&k, ".")
	editor.clipboard_came(&k.e, "Y")
	testing.expect_value(t, testkit.text(&k), "aXYb\n")
	testkit.put(&k, "ab ab\n")
	testkit.press(&k, "vl\"+p")
	editor.clipboard_came(&k.e, "X")
	testkit.press(&k, "w.")
	editor.clipboard_came(&k.e, "Y")
	testing.expect_value(t, testkit.text(&k), "X Y\n")

	// So does a macro, whose other keys wait.
	testkit.put(&k, "ab\ncd\n")
	testkit.press(&k, "qa\"+p")
	editor.clipboard_came(&k.e, "X")
	testkit.press(&k, "j0q@a")
	editor.clipboard_came(&k.e, "Y")
	testing.expect_value(t, testkit.text(&k), "aXb\ncYd\n")

	// An Escape of the macro is no wish to give up.
	testkit.put(&k, "ab\ncd\n")
	testkit.press(&k, "qa\"+p")
	editor.clipboard_came(&k.e, "X")
	testkit.press(&k, "A;\ej0q@a")
	testing.expect(t, k.e.hold.active)
	editor.clipboard_came(&k.e, "Y")
	testing.expect_value(t, testkit.text(&k), "aXb;\ncYd;\n")
	// Its keys come before those typed after it: x is for where j0 went.
	testkit.put(&k, "ab\ncd\n")
	testkit.press(&k, "qa\"+p")
	editor.clipboard_came(&k.e, "X")
	testkit.press(&k, "j0q\"+p@ax")
	editor.clipboard_came(&k.e, "Y")
	editor.clipboard_came(&k.e, "Z")
	testing.expect_value(t, testkit.text(&k), "aXb\nYZd\n")
}

// The dot must do the last change, also after a paste that did not happen.
@(test)
a_paste_given_up_is_not_repeated :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.put(&k, "one two three four\n")
	testkit.press(&k, "x0v\"+p\e")
	testing.expect_value(t, k.e.mode, editor.VISUAL)
	testkit.press(&k, "wd")
	testing.expect_value(t, testkit.text(&k), "wo three four\n")
	testkit.press(&k, ".")
	testing.expect(t, !k.e.hold.active)
	testing.expect_value(t, testkit.text(&k), "o three four\n")
}

@(test)
a_clipboard_that_does_not_come_changes_nothing :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	// Escape gives up, and an answer after that is not wanted.
	testkit.put(&k, "ab\n")
	testkit.press(&k, "\"+px\e")
	testing.expect(t, !k.e.hold.active)
	testing.expect(t, !k.e.clipboard_read.wanted)
	editor.clipboard_came(&k.e, "XY")
	testing.expect_value(t, testkit.text(&k), "ab\n")

	// So does waiting too long. What was typed meanwhile is dropped.
	testkit.press(&k, "\"+px")
	editor.tick(&k.e, force = true)
	testing.expect(t, k.e.hold.active)
	testing.expect(t, strings.contains(k.e.message.text, "Waiting"))
	editor.tick(&k.e, force = true)
	testing.expect(t, !k.e.hold.active)
	testing.expect(t, k.e.message.error)
	testing.expect_value(t, testkit.text(&k), "ab\n")

	// Nothing in it.
	testkit.press(&k, "v\"+p")
	editor.clipboard_came(&k.e, "")
	testing.expect(t, k.e.message.error)
	testing.expect_value(t, testkit.text(&k), "ab\n")
	testkit.press(&k, "\e")

	// An answer nobody asked for.
	editor.clipboard_came(&k.e, "XY")
	testing.expect_value(t, testkit.text(&k), "ab\n")
}

@(test)
dragging_selects_and_copies :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k, 12, 20) // 10 rows of text, 4 columns of gutter
	defer testkit.stop(&k)
	mouse :: proc(k: ^testkit.Kit, reports: ..string) {
		for report in reports {
			editor.draw(&k.e)
			testkit.press(k, report)
		}
	}
	d := k.e.current
	testkit.put(&k, "one two\nthree four\nfive\n")
	mouse(&k, "\x1b[<0;5;1M", "\x1b[<32;6;1M", "\x1b[<32;7;1M")
	testing.expect_value(t, k.e.mode, editor.VISUAL)
	testing.expect_value(t, d.view.selection, [2]int{0, 3})
	testing.expect_value(t, taken(&k), "") // not before the button is up
	mouse(&k, "\x1b[<0;7;1m")
	testing.expect_value(t, taken(&k), "one")
	testing.expect_value(t, k.e.message.text, "Copied")
	testing.expect_value(t, d.view.selection, [2]int{0, 3}) // it still shows what

	// Backwards and over lines; p has it, too.
	mouse(&k, "\x1b[<0;9;2M", "\x1b[<32;9;1M", "\x1b[<0;9;1m")
	testing.expect_value(t, taken(&k), "two\nthree")
	testkit.press(&k, "\eG0p")
	testing.expect_value(t, testkit.text(&k), "one two\nthree four\nftwo\nthreeive\n")

	// A click, and one that comes back to where it was, copy nothing.
	testkit.put(&k, "one two\nthree four\nfive\n")
	mouse(&k, "\x1b[<0;5;1M", "\x1b[<0;5;1m")
	mouse(&k, "\x1b[<0;5;1M", "\x1b[<32;6;1M", "\x1b[<32;5;1M", "\x1b[<0;5;1m")
	testing.expect_value(t, taken(&k), "")
	testing.expect_value(t, k.e.mode, editor.NORMAL)
	// Nor does a drag that began nowhere, or that a key ended.
	mouse(&k, "\x1b[<0;5;11M", "\x1b[<32;6;1M", "\x1b[<0;6;1m")
	mouse(&k, "\x1b[<32;8;1M", "\x1b[<0;8;1m")
	mouse(&k, "\x1b[<0;5;1M", "\x1b[<32;7;1M", "\x1b[27u", "\x1b[<32;8;1M", "\x1b[<0;8;1m")
	testing.expect_value(t, taken(&k), "")
	testing.expect_value(t, k.e.mode, editor.NORMAL)

	// While typing, typing goes on: what is selected is not in danger.
	testkit.put(&k, "one two\n")
	testkit.press(&k, "A")
	mouse(&k, "\x1b[<0;15;1M", "\x1b[<32;9;1M", "\x1b[<0;9;1m")
	testing.expect_value(t, taken(&k), "two")
	testing.expect_value(t, k.e.mode, editor.INSERT)
	testkit.press(&k, "X\e")
	testing.expect_value(t, testkit.text(&k), "one Xtwo\n")

	// Keys act on the selection, but the dot does not do it to something else.
	testkit.put(&k, "one two\n")
	mouse(&k, "\x1b[<0;5;1M", "\x1b[<32;8;1M", "\x1b[<0;8;1m")
	testkit.press(&k, "d")
	testing.expect_value(t, testkit.text(&k), "two\n")
	testkit.press(&k, "x.")
	testing.expect_value(t, testkit.text(&k), "o\n")

	// What comes after a drag is repeated as ever: typing, and a command after
	// a click that shook.
	testkit.put(&k, "one two\n")
	testkit.press(&k, "x")
	testkit.press(&k, "i")
	mouse(&k, "\x1b[<0;5;1M", "\x1b[<32;6;1M", "\x1b[<0;6;1m")
	testkit.press(&k, "X\e.")
	testing.expect_value(t, testkit.text(&k), "nXXe two\n")
	testkit.put(&k, "one two\n")
	testkit.press(&k, "D")
	testkit.put(&k, "one two\n")
	mouse(&k, "\x1b[<0;5;1M", "\x1b[<32;6;1M", "\x1b[<32;5;1M", "\x1b[<0;5;1m")
	testkit.press(&k, "x.")
	testing.expect_value(t, testkit.text(&k), "e two\n")

	// What was clicked stays the beginning when the cursor is taken elsewhere,
	// and a key held down with the button does not matter.
	testkit.put(&k, "one\ntwo\nthree\n")
	mouse(&k, "\x1b[<0;5;1M")
	editor.move(d, 8)
	mouse(&k, "\x1b[<48;6;2M", "\x1b[<16;6;2m")
	testing.expect_value(t, taken(&k), "one\ntw")
	testkit.press(&k, "\e")

	// When the text under the selection is replaced, typing still goes on.
	testkit.put(&k, "one two\n")
	testkit.press(&k, "i")
	mouse(&k, "\x1b[<0;5;1M", "\x1b[<32;8;1M")
	testing.expect_value(t, k.e.mode, editor.VISUAL)
	editor.insert(&k.e, 0, 4, "1")
	mouse(&k, "\x1b[<32;9;1M", "\x1b[<0;9;1m")
	testing.expect_value(t, k.e.mode, editor.INSERT)
	testkit.press(&k, "\e")

	// Below the last row the text comes up, one row for each report.
	testkit.put(&k, strings.repeat("line\n", 30, context.temp_allocator))
	mouse(&k, "\x1b[<0;5;1M", "\x1b[<32;5;11M", "\x1b[<32;6;12M", "\x1b[<0;6;12m")
	testing.expect_value(t, d.view.top, 10)
	testing.expect_value(t, len(taken(&k)), 11 * 5 + 2)

	// It stays in the pane where it began.
	testkit.stop(&k)
	k = {}
	testkit.start(&k, 12, 41)
	testkit.put(&k, "abc\ndef\n")
	testkit.press(&k, ":vsplit\r")
	right := k.e.active_pane
	mouse(&k, "\x1b[<0;27;1M", "\x1b[<32;6;2M", "\x1b[<0;6;2m")
	testing.expect_value(t, k.e.active_pane, right)
	testing.expect_value(t, taken(&k), "bc\nd")
}
