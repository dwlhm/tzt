package keys_tests

import "core:testing"
import "tzt:keys"

@(private = "file")
Case :: struct {
	bytes: string,
	want:  keys.Key,
}

@(test)
every_cut_gives_the_same_keys :: proc(t: ^testing.T) {
	cases := []Case {
		{"a", {char = 'a'}},
		{"é", {char = 'é'}},
		{"漢", {char = '漢'}},
		{"\r", {name = .Enter}},
		{"\x7f", {name = .Backspace}},
		{"\x12", {char = 'r', mods = {.Ctrl}}},
		{"\x1b[A", {name = .Up}},
		{"\x1bOB", {name = .Down}},
		{"\x1b[1;5C", {name = .Right, mods = {.Ctrl}}},
		{"\x1b[3~", {name = .Delete}},
		{"\x1b[27u", {name = .Escape}},
		{"\x1b[114;5u", {char = 'r', mods = {.Ctrl}}},
		{"\x1b[Z", {name = .Tab, mods = {.Shift}}},
		{"\x1bx", {char = 'x', mods = {.Alt}}},
		{"\x1b[200~a\nb\x1b[A\x1b[201~", {name = .Paste, text = "a\nb\x1b[A"}},
		{"\x1b[<0;1;1M", {name = .Mouse_Click}},
		{"\x1b[<0;12;5M", {name = .Mouse_Click, row = 4, col = 11}},
		{"\x1b[<64;300;200M", {name = .Mouse_Scroll_Up, row = 199, col = 299}},
		{"\x1b[<65;3;4M", {name = .Mouse_Scroll_Down, row = 3, col = 2}},
	}
	for c in cases do for cut in 0 ..= len(c.bytes) {
		d: keys.Decoder
		defer keys.destroy(&d)
		keys.feed(&d, transmute([]u8)c.bytes[:cut])
		key, ok := keys.next(&d)
		testing.expectf(t, ok == (cut == len(c.bytes)), "%q cut at %d", c.bytes, cut)
		if !ok {
			keys.feed(&d, transmute([]u8)c.bytes[cut:])
			key, ok = keys.next(&d)
		}
		testing.expect(t, ok)
		testing.expect_value(t, key, c.want)
		testing.expect(t, !keys.waiting(&d))
	}
}

@(test)
a_lone_escape_is_a_key_once_input_settles :: proc(t: ^testing.T) {
	d: keys.Decoder
	defer keys.destroy(&d)
	keys.feed(&d, {0x1b})
	_, early := keys.next(&d)
	testing.expect(t, !early)
	key, ok := keys.next(&d, settle = true)
	testing.expect(t, ok)
	testing.expect_value(t, key.name, keys.Name.Escape)
}

@(test)
bytes_that_are_no_key_are_skipped :: proc(t: ^testing.T) {
	d: keys.Decoder
	defer keys.destroy(&d)
	keys.feed(&d, transmute([]u8)string("\xff\x1b[?1;2c\x1b[99999999999999999999;9uq"))
	key, ok := keys.next(&d)
	testing.expect(t, ok)
	testing.expect_value(t, key, keys.Key{char = 'q'})
}

@(test)
mouse_reports_without_a_use_are_skipped :: proc(t: ^testing.T) {
	for report in ([]string {
		"\x1b[<0;3;4m", // released
		"\x1b[<64;3;4m",
		"\x1b[<1;3;4M", // middle button
		"\x1b[<2;3;4M", // right button
		"\x1b[<16;3;4M", // Ctrl held
		"\x1b[<32;3;4M", // dragged
		"\x1b[<M",
		"\x1b[<0M",
		"\x1b[<0;3M",
		"\x1b[<0;;4M",
		"\x1b[<0;3;4;5M",
		"\x1b[<0;0;4M",
		"\x1b[<0;3;0M",
		"\x1b[<0;-3;4M",
		"\x1b[<?;3;4M",
	}) {
		d: keys.Decoder
		defer keys.destroy(&d)
		keys.feed(&d, transmute([]u8)report)
		skipped, early := keys.next(&d)
		testing.expectf(t, !early, "%q became %v", report, skipped)
		testing.expectf(t, !keys.waiting(&d), "%q is left over", report)
		keys.feed(&d, {'q'})
		key, ok := keys.next(&d)
		testing.expect(t, ok)
		testing.expect_value(t, key, keys.Key{char = 'q'})
	}
}
