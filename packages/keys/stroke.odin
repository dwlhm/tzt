package keys

// How keys are written in tables and in the config file: "gd", "<C-w>v",
// "<Esc>". A "<" that stands for itself is <lt>.

import "core:strings"
import "core:unicode/utf8"

// Stroke is a key without what only one press of it has.
Stroke :: struct {
	name: Name,
	char: rune,
	mods: Mods,
}

stroke_of :: proc(key: Key) -> Stroke {
	return {key.name, key.char, key.mods}
}

// read_stroke reads the first key of s and how many bytes it takes.
read_stroke :: proc(s: string) -> (stroke: Stroke, size: int, ok: bool) {
	if s == "" do return
	if s[0] == '<' {
		end := strings.index_byte(s, '>')
		if end < 0 do return
		stroke, ok = _tag(s[1:end])
		return stroke, end + 1, ok
	}
	r, n := utf8.decode_rune(s)
	return {char = r}, n, !(r == utf8.RUNE_ERROR && n <= 1)
}

@(private)
TAGS := [?]struct {
	tag:    string,
	stroke: Stroke,
} {
	{"Esc", {name = .Escape}},
	{"ESC", {name = .Escape}},
	{"Escape", {name = .Escape}},
	{"CR", {name = .Enter}},
	{"Enter", {name = .Enter}},
	{"Return", {name = .Enter}},
	{"Tab", {name = .Tab}},
	{"BS", {name = .Backspace}},
	{"Backspace", {name = .Backspace}},
	{"Del", {name = .Delete}},
	{"Up", {name = .Up}},
	{"Down", {name = .Down}},
	{"Left", {name = .Left}},
	{"Right", {name = .Right}},
	{"Home", {name = .Home}},
	{"End", {name = .End}},
	{"PageUp", {name = .Page_Up}},
	{"PageDown", {name = .Page_Down}},
	{"Space", {char = ' '}},
	{"C-Space", {char = ' ', mods = {.Ctrl}}},
	{"lt", {char = '<'}},
}

@(private)
_tag :: proc(tag: string) -> (stroke: Stroke, ok: bool) {
	for known in TAGS do if known.tag == tag do return known.stroke, true
	if len(tag) < 3 || tag[0] != 'C' && tag[0] != 'c' || tag[1] != '-' do return
	r, size := utf8.decode_rune(tag[2:])
	if size != len(tag) - 2 || r == utf8.RUNE_ERROR do return
	if r >= 'A' && r <= 'Z' do r += 'a' - 'A'
	return {char = r, mods = {.Ctrl}}, true
}
