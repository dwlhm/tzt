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
