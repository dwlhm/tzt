package vim_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:rope"
import "tzt:testkit"

@(private = "file")
ABOVE :: "one two\n(three) x\n"

@(private = "file")
part :: proc(k: ^testkit.Kit, draft: string) -> ^editor.Document {
	text := strings.concatenate({ABOVE, draft}, context.temp_allocator)
	return editor.new_scratch(&k.e, "part", {}, nil, transmute([]u8)text, draft = len(ABOVE))
}

// Every way to edit, tried in the Readout, leaves the text, the register and
// the mode as they were.
@(test)
nothing_edits_a_readout :: proc(t: ^testing.T) {
	for keys in ([]string{
		"x", "X", "dd", "dw", "D", "C", "S", "s", "cc", "cw", "a", "A", "I", "o", "O", "p", "P", "J", "rz", "~",
		"g~w", "gUw", "guw", ">>", "<<", "==", "gcc", "dG", "dj", "2dd", "diw", "ci(", "\x01",
		"vd", "vc", "vjd", "Vd", "Vc", "V>", "V~", "VJ", "Vp", "vrz", "VGd", "vU", "Vgc",
		"\x16jd", "\x16jc", "\x16jI", "\x16jA",
		":s/o/0/\r", ":%s/o/0/\r", ":d\r", ":%d\r", ":r !echo no\r",
	}) {
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		d := part(&k, "mine o\n")
		testkit.press(&k, "wyiw") // "two"
		before := testkit.text(&k)
		testkit.press(&k, keys)
		mode := k.e.mode
		testkit.press(&k, "\e\e")
		testing.expectf(t, testkit.text(&k) == before, "%q: %q", keys, testkit.text(&k))
		testing.expectf(t, mode != editor.INSERT, "%q types", keys)
		testing.expectf(t, !editor.modified(d), "%q", keys)
		editor.move(d, len(ABOVE))
		testkit.press(&k, "P")
		testing.expectf(t, testkit.text(&k) == ABOVE + "twomine o\n", "%q changed the register: %q", keys, testkit.text(&k))
	}
}

@(test)
the_draft_is_edited_as_any_text :: proc(t: ^testing.T) {
	Case :: struct {
		keys, after: string, // from the start of the Draft
	}
	for c in ([]Case{
		{"x", "ine\nlast\n"},
		{"dd", "last\n"},
		{"dG", "\n"}, // there is always a line to type in
		{"dGu", "mine\nlast\n"},
		{"ddu", "mine\nlast\n"},
		{"ddu\x12", "last\n"},
		{"Onew\e", "new\nmine\nlast\n"},
		{"J", "mine last\n"},
		{"yyP", "mine\nmine\nlast\n"},
		{"ccnew\e", "new\nlast\n"},
		{"i\x7f\e", "mine\nlast\n"}, // Backspace stops at the Readout
		{"i\x17\e", "mine\nlast\n"},
		{"ggyyGp", "mine\nlast\none two\n"},
		{"dk", "mine\nlast\n"}, // up into the Readout
		{"db", "mine\nlast\n"},
		{"dgg", "mine\nlast\n"},
	}) {
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		d := part(&k, "mine\nlast\n")
		editor.move(d, d.draft)
		testkit.press(&k, c.keys)
		testing.expectf(t, testkit.text(&k) == strings.concatenate({ABOVE, c.after}, context.temp_allocator), "%q: %q", c.keys, testkit.text(&k))
		testing.expect_value(t, d.draft, len(ABOVE))
	}
}

// The line break above it is not of the Draft, also when that has one line
// without an end.
@(test)
the_only_line_of_a_draft_can_go :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	for keys in ([]string{"dd", "Vd", "vd$x", "4x", "A\x17\e", "D", ":d\r"}) {
		d := part(&k, "mine")
		editor.move(d, d.draft)
		testkit.press(&k, keys)
		testkit.press(&k, "ddinew\e")
		testing.expectf(t, testkit.text(&k) == ABOVE + "new\n", "%q: %q", keys, testkit.text(&k))
	}
}

@(test)
i_in_a_readout_goes_to_the_draft :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	part(&k, "mine")
	testkit.press(&k, "ggi!\e")
	testing.expect_value(t, testkit.text(&k), ABOVE + "mine!")

	d := editor.new_scratch(&k.e, "all", {}, nil, transmute([]u8)string("one\n"), draft = editor.READOUT)
	testkit.press(&k, "ix")
	testing.expect(t, k.e.mode != editor.INSERT)
	testing.expect_value(t, testkit.text(&k), "one\n")
	testing.expect_value(t, d.view.cursor, 0)
}

// Reading is as anywhere.
@(test)
a_readout_can_be_read :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	d := editor.new_scratch(&k.e, "all", {}, nil, transmute([]u8)string("one\ntwo\n"), draft = editor.READOUT)
	testkit.press(&k, "/two\r")
	testing.expect_value(t, d.view.cursor, 4)
	testkit.press(&k, "Vy")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	editor.new_scratch(&k.e, "other", {}, nil, nil)
	testkit.press(&k, "P")
	testing.expect(t, strings.has_prefix(testkit.text(&k), "two\n"), testkit.text(&k))
}

// Pasted over a selection, a register leaves as much in a Draft as in any other
// text, also when all of the Draft was selected.
@(test)
pasting_over_a_draft_leaves_no_line_behind :: proc(t: ^testing.T) {
	paste :: proc(t: ^testing.T, above, draft, copy, keys: string) -> string {
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		editor.new_scratch(&k.e, "from", {}, nil, transmute([]u8)string("L1 x\nL2\n"))
		testkit.press(&k, copy)
		whole := strings.concatenate({above, draft}, context.temp_allocator)
		d := editor.new_scratch(&k.e, "part", {}, nil, transmute([]u8)whole, draft = len(above))
		editor.move(d, len(above))
		testkit.press(&k, keys)
		after := testkit.text(&k)
		testing.expectf(t, strings.has_prefix(after, above) && d.draft == len(above), "%q in %q: %q", keys, draft, after)
		testkit.press(&k, "u")
		testing.expectf(t, testkit.text(&k) == whole, "%q in %q is not one step: %q", keys, draft, testkit.text(&k))
		return after[len(above):]
	}
	for copy in ([]string{"yy", "yj", "yiw"}) {
		for draft in ([]string{"mine\n", "mine", "a\nb\n", "a\nb", "\n"}) {
			for keys in ([]string{"Vp", "VGp", "GVp", "V3p", "vp", "vGp", "v$p"}) {
				plain, part := paste(t, "", draft, copy, keys), paste(t, ABOVE, draft, copy, keys)
				testing.expectf(t, part == plain, "%s, %q in %q: %q, elsewhere %q", copy, keys, draft, part, plain)
			}
		}
	}
	// What was replaced is not kept, so the dot pastes the same again.
	testing.expect_value(t, paste(t, ABOVE, "a\nb\nc\n", "yy", "jVp"), "a\nL1 x\nc\n")
	{
		k: testkit.Kit
		testkit.start(&k)
		defer testkit.stop(&k)
		testkit.put(&k, "a\nb\nc\nd\n")
		testkit.press(&k, "yyjVpj.")
		testing.expect_value(t, testkit.text(&k), "a\na\na\nd\n")
	}
	testing.expect_value(t, paste(t, ABOVE, "mine\n", "yy", "Vp"), "L1 x\n")
	testing.expect_value(t, paste(t, ABOVE, "mine", "yy", "Vp"), "L1 x")
}

// There is nothing to put there, so what is selected stays.
@(test)
an_empty_register_replaces_nothing :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.put(&k, "one\ntwo\n")
	for keys in ([]string{"\"qVp", "V\"qp", "v\"qp"}) {
		testkit.press(&k, keys)
		testing.expectf(t, testkit.text(&k) == "one\ntwo\n", "%q: %q", keys, testkit.text(&k))
		testing.expectf(t, k.e.message.error && k.e.mode == editor.NORMAL, "%q: %q", keys, k.e.message.text)
		testkit.press(&k, "\e")
	}
}

// The keys that come after a refused one were text for it. They must not act as
// commands, whoever presses them.
@(test)
a_refusal_ends_a_replay :: proc(t: ^testing.T) {
	for typed in ([]string{"cwGdd\e", "oGdd\rx\e", "A done\e"}) {
		for macro in ([]bool{false, true}) {
			k: testkit.Kit
			testkit.start(&k)
			defer testkit.stop(&k)
			d := part(&k, "mine a\nkeep\nlast\n")
			editor.move(d, d.draft)
			testkit.press(&k, fmt.tprintf("qa%sq", typed) if macro else typed)
			before := testkit.text(&k)
			testkit.press(&k, "gg")
			testkit.press(&k, "3@a" if macro else ".")
			testing.expectf(t, testkit.text(&k) == before, "%q, macro %v: %q", typed, macro, testkit.text(&k))
			testing.expectf(t, k.e.message.error && k.e.mode != editor.INSERT, "%q, macro %v: %q", typed, macro, k.e.message.text)

			// In a list the recorded Escape does not close it, nor Enter follow.
			list := editor.new_scratch(&k.e, "list", {dismissable = true, follow = proc(_: rawptr, _, _: string, _: int) -> editor.Follow_Target {
				return {path = "/nowhere", line = -1}
			}}, nil, transmute([]u8)string("one\ntwo\n"), draft = editor.READOUT)
			testkit.press(&k, "@a" if macro else ".")
			testing.expectf(t, k.e.current == list, "%q, macro %v left the list", typed, macro)
		}
	}

	// Refused while typing: it is over, and the next key is a command.
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	d := part(&k, "ab\ncd\n")
	editor.move(d, d.draft + 1)
	testkit.press(&k, "i\x7fx\e")
	testing.expect_value(t, testkit.text(&k), ABOVE + "xb\ncd\n")
	testkit.press(&k, ".")
	testing.expect(t, k.e.mode != editor.INSERT)
	testkit.press(&k, "u")
	testing.expect_value(t, testkit.text(&k), ABOVE + "ab\ncd\n")
}

// The clipboard comes late, and the rest of a macro has waited for it.
@(test)
a_late_refusal_drops_the_rest_of_a_macro :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	d := part(&k, "ab\ncd\nef\n")
	editor.move(d, d.draft)
	testkit.press(&k, "qa\"+p")
	editor.clipboard_came(&k.e, "X")
	testkit.press(&k, "Gddq")
	before := testkit.text(&k)
	editor.move(d, d.draft)
	testkit.press(&k, "@a")
	testing.expect(t, k.e.hold.active)
	editor.set_draft(d, editor.READOUT)
	editor.clipboard_came(&k.e, "NO")
	testkit.press(&k, "")
	testing.expect_value(t, len(k.e.hold.keys), 0)
	testing.expect_value(t, testkit.text(&k), before)
	testing.expect(t, strings.contains(k.e.message.text, "read-only"), k.e.message.text)
}

// Refused edits do not run shell commands, ask the clipboard, wait for another
// key, or paste from the last line of a Readout into the Draft below it.
@(test)
readout_refuses_before_side_effects :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "draft-refuse")
	defer testkit.discard(dir)
	marker := fmt.tprintf("%s/ran", dir)

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	d := part(&k, "mine\n")

	// A repeatable edit in the Draft, to see that refused pastes keep ".".
	editor.move(d, d.draft)
	testkit.press(&k, "x")
	testing.expect_value(t, testkit.text(&k), ABOVE + "ine\n")

	// On the last line of the Readout (right above the Draft): linewise p,
	// "+p, "+P, :r !cmd and :shell-filter are all refused up front.
	testkit.press(&k, "ggyyj")
	for keys in ([]string{
		"p",
		"P",
		"\"+p",
		"\"+P",
		fmt.tprintf(":r !touch %s\r", marker),
		fmt.tprintf(":shell-filter 0 4 touch %s\r", marker),
	}) {
		testkit.press(&k, keys)
		testing.expectf(t, k.e.message.error && strings.contains(k.e.message.text, "read-only"), "%q: %q", keys, k.e.message.text)
		testing.expectf(t, !k.e.clipboard_read.wanted, "%q asked the clipboard", keys)
	}
	testing.expect(t, !os.exists(marker), "refused shell command ran")
	testing.expect_value(t, testkit.text(&k), ABOVE + "ine\n")

	// r, yss, ds and cs refuse at once, so the next j still moves down.
	for keys in ([]string{"r", "yss", "ds", "cs"}) {
		testkit.press(&k, "gg")
		testkit.press(&k, keys)
		testing.expectf(t, k.e.message.error && strings.contains(k.e.message.text, "read-only"), "%q: %q", keys, k.e.message.text)
		testkit.press(&k, "j")
		testing.expectf(t, rope.line_of(d.text, d.view.cursor) == 1, "%q ate the next key", keys)
	}

	// "." still repeats x after all refused commands above (including "+p).
	editor.move(d, d.draft)
	testkit.press(&k, ".")
	testing.expect_value(t, testkit.text(&k), ABOVE + "ne\n")

	// A clipboard answer arriving after a Draft became a Readout is refused.
	testkit.press(&k, "\"+p")
	testing.expect(t, k.e.clipboard_read.wanted)
	editor.set_draft(d, editor.READOUT)
	editor.clipboard_came(&k.e, "NO")
	testing.expect(t, k.e.message.error && strings.contains(k.e.message.text, "read-only"), k.e.message.text)
	testing.expect_value(t, testkit.text(&k), ABOVE + "ne\n")
}
