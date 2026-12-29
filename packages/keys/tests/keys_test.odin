package keys_tests

import "core:fmt"
import "core:strings"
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
		{"\x1b[<32;3;4M", {name = .Mouse_Drag, row = 3, col = 2}},
		{"\x1b[<0;3;4m", {name = .Mouse_Release, row = 3, col = 2}},
		{"\x1b[<48;3;4M", {name = .Mouse_Drag, row = 3, col = 2}}, // Ctrl held
		{"\x1b[<8;3;4m", {name = .Mouse_Release, row = 3, col = 2}}, // Alt held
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

// Once the terminal was asked, no part of what it says is taken for a key,
// however it arrives.
@(test)
answers_are_no_keys :: proc(t: ^testing.T) {
	answers := "\x1bP>|ghostty 1.2\x1b\\\x1b_Gi=1;OK\x1b\\\x1b[?62;22c"
	want := []string{"\x1bP>|ghostty 1.2", "\x1b_Gi=1;OK", "\x1b[?62;22c"}
	for cut in 0 ..= len(answers) {
		d := keys.Decoder{asked = true}
		defer keys.destroy(&d)
		got := make([dynamic]string, context.temp_allocator)
		for part in ([]string{answers[:cut], answers[cut:], "q"}) {
			keys.feed(&d, transmute([]u8)part)
			for key in keys.next(&d) do append(&got, strings.clone(key.text, context.temp_allocator) if key.name == .Reply else fmt.tprint(key.char))
		}
		testing.expectf(t, len(got) == 4 && got[3] == "q", "cut at %d: %q", cut, got[:])
		for text, i in want do testing.expect_value(t, got[i], text)
	}

	// Keys that start like an answer are still keys when nothing follows.
	for c in ([]struct {
		bytes: string,
		want:  keys.Key,
	}{{"\x1b", {name = .Escape}}, {"\x1bP", {char = 'P', mods = {.Alt}}}, {"\x1b_", {char = '_', mods = {.Alt}}}}) {
		d := keys.Decoder{asked = true}
		defer keys.destroy(&d)
		keys.feed(&d, transmute([]u8)c.bytes)
		_, early := keys.next(&d)
		testing.expect(t, !early)
		key, ok := keys.next(&d, settle = true)
		testing.expect(t, ok)
		testing.expect_value(t, key, c.want)
	}

	// An answer without an end does not hold up the keyboard for ever.
	d := keys.Decoder{asked = true}
	defer keys.destroy(&d)
	keys.feed(&d, transmute([]u8)strings.concatenate({"\x1b_G", strings.repeat("x", 2000, context.temp_allocator)}, context.temp_allocator))
	_, ok := keys.next(&d, settle = true)
	testing.expect(t, !ok && !keys.waiting(&d))
}

// What the clipboard has is never taken for keys, asked or not, however it
// arrives and however long it takes.
@(test)
the_clipboard_is_no_keys :: proc(t: ^testing.T) {
	for end in ([]string{"\x1b\\", "\x07"}) {
		answer := strings.concatenate({"\x1b]52;c;ZGRkZA==", end}, context.temp_allocator)
		for cut in 0 ..= len(answer) {
			d: keys.Decoder
			defer keys.destroy(&d)
			keys.feed(&d, transmute([]u8)answer[:cut])
			key, ok := keys.next(&d)
			// A pause: only the first bytes can still be a key by themselves.
			if !ok && cut >= len(keys.REPLY_CLIPBOARD) && cut < len(answer) - 1 {
				_, early := keys.next(&d, settle = true)
				testing.expectf(t, !early, "%q cut at %d", answer, cut)
			}
			testing.expect_value(t, ok, cut == len(answer))
			keys.feed(&d, transmute([]u8)answer[cut:])
			if !ok do key, ok = keys.next(&d)
			testing.expectf(t, ok, "%q cut at %d", answer, cut)
			testing.expect_value(t, key, keys.Key{name = .Reply, text = "\x1b]52;c;ZGRkZA=="})
			testing.expect(t, !keys.waiting(&d))
		}
	}

	// One without an end gives the keyboard back at the next key that begins
	// with an escape.
	d: keys.Decoder
	defer keys.destroy(&d)
	keys.feed(&d, transmute([]u8)string("\x1b]52;c;ZGRk\x1b[27uq"))
	key, _ := keys.next(&d)
	testing.expect_value(t, key, keys.Key{name = .Escape})
	key, _ = keys.next(&d)
	testing.expect_value(t, key, keys.Key{char = 'q'})
	keys.feed(&d, transmute([]u8)string("\x1b]52;c;ZGRk\x1b"))
	_, ok := keys.next(&d)
	testing.expect(t, !ok)
	key, ok = keys.next(&d, settle = true)
	testing.expect(t, ok)
	testing.expect_value(t, key, keys.Key{name = .Escape})

	// Alt with ] is still a key.
	keys.feed(&d, transmute([]u8)string("\x1b]"))
	_, ok = keys.next(&d)
	testing.expect(t, !ok)
	key, _ = keys.next(&d, settle = true)
	testing.expect_value(t, key, keys.Key{char = ']', mods = {.Alt}})
}

@(test)
mouse_reports_without_a_use_are_skipped :: proc(t: ^testing.T) {
	for report in ([]string {
		"\x1b[<2;3;4m", // right button released
		"\x1b[<32;3;4m",
		"\x1b[<64;3;4m",
		"\x1b[<1;3;4M", // middle button
		"\x1b[<2;3;4M", // right button
		"\x1b[<16;3;4M", // Ctrl held
		"\x1b[<34;3;4M", // dragged with the right button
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
