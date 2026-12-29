package keys

// Bytes from the terminal to key presses: legacy xterm sequences, the kitty
// keyboard protocol's CSI u form, bracketed paste, and SGR 1006 mouse reports.

import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

Name :: enum u8 {
	Char, // Key.char says which
	Paste, // Key.text holds it
	Escape,
	Enter,
	Tab,
	Backspace,
	Delete,
	Up,
	Down,
	Left,
	Right,
	Home,
	End,
	Page_Up,
	Page_Down,
	Mouse_Click, // the left button went down at Key.row, Key.col
	Mouse_Drag, // and is there now, still down
	Mouse_Release, // and went up there
	Mouse_Scroll_Up,
	Mouse_Scroll_Down,
	Reply, // no key: Key.text is what the terminal answered
}

Mod :: enum u8 {
	Shift, // only set when it is not already part of char
	Alt,
	Ctrl,
	Super,
}
Mods :: bit_set[Mod; u8]

Key :: struct {
	name:     Name,
	mods:     Mods,
	char:     rune,
	text:     string,
	row, col: int, // the screen cell of a mouse key, from 0
}

Decoder :: struct {
	bytes: [dynamic]u8,
	read:  int, // bytes already turned into keys
	// The terminal was asked something, so what starts like an answer is one and
	// not Alt with a letter.
	asked: bool,
}

PASTE_START :: "\x1b[200~"
PASTE_END :: "\x1b[201~"

destroy :: proc(d: ^Decoder) {
	delete(d.bytes)
}

feed :: proc(d: ^Decoder, bytes: []u8) {
	remove_range(&d.bytes, 0, d.read)
	d.read = 0
	append(&d.bytes, ..bytes)
}

// waiting reports whether the bytes left could still become a longer key.
waiting :: proc(d: ^Decoder) -> bool {
	return d.read < len(d.bytes)
}

// next returns the next whole key. With settle, no more bytes are expected
// soon, so an unfinished sequence is read for what it is: a lone ESC is the
// Escape key. A paste stays unfinished until its end arrives. Key.text is
// valid until the next feed.
next :: proc(d: ^Decoder, settle := false) -> (key: Key, ok: bool) {
	for d.read < len(d.bytes) {
		rest := string(d.bytes[d.read:])
		size: int
		known: bool
		if d.asked {
			key, size, known = _decode_reply(rest)
			if size == 0 && _starts_reply(rest, settle) {
				if len(rest) < REPLY_MAX do return {}, false
				size = len(rest) // no terminal says that much
			}
		}
		if size == 0 {
			// Never keys, also when the answer comes after nobody waits for it:
			// they would be commands.
			if strings.has_prefix(rest, REPLY_CLIPBOARD) {
				key, size, known = _decode_clipboard(rest, settle)
				if size == 0 do return {}, false
			} else if !settle && strings.has_prefix(REPLY_CLIPBOARD, rest) {
				return {}, false
			}
		}
		if size == 0 do key, size, known = _decode(rest)
		if size == 0 {
			if !settle || strings.has_prefix(rest, PASTE_START) do return {}, false
			key, size, known = {name = .Escape}, 1, true
			if rest[0] != 0x1b do known = false
		}
		d.read += size
		if known do return key, true
	}
	return {}, false
}

@(private)
REPLY_MAX :: 1024

// How answers start: the name of the terminal, what it says about pictures,
// and what it is, which every terminal answers.
REPLY_NAME :: "\x1bP>|"
REPLY_PICTURE :: "\x1b_G"
REPLY_KIND :: "\x1b[?"

// REPLY_CLIPBOARD starts what the clipboard has: its name, ";" and base64.
REPLY_CLIPBOARD :: "\x1b]52;"

// _decode_clipboard reads the answer about the clipboard, which may be long
// and slow. Size 0: its end is not there yet. Another key ends it, too.
@(private)
_decode_clipboard :: proc(s: string, settle: bool) -> (key: Key, size: int, known: bool) {
	body := s[len(REPLY_CLIPBOARD):]
	if bell := strings.index_byte(body, 0x07); bell >= 0 {
		// An escape before it is looked for only in front of it.
		body = body[:bell + 1]
	}
	escape := strings.index_byte(body, 0x1b)
	if escape < 0 {
		if len(body) == 0 || body[len(body) - 1] != 0x07 do return
		size = len(REPLY_CLIPBOARD) + len(body)
		return {name = .Reply, text = s[:size - 1]}, size, true
	}
	end := len(REPLY_CLIPBOARD) + escape
	if end + 1 == len(s) do return {}, end if settle else 0, false
	if s[end + 1] == '\\' do return {name = .Reply, text = s[:end]}, end + 2, true
	return {}, end, false
}

// _starts_reply tells whether s is an answer that goes on. Its first bytes may
// also be a key, and with settle they are.
@(private)
_starts_reply :: proc(s: string, settle: bool) -> bool {
	for start in ([]string{REPLY_NAME, REPLY_PICTURE, REPLY_KIND}) {
		if strings.has_prefix(s, start) || !settle && strings.has_prefix(start, s) do return true
	}
	return false
}

// _decode_reply reads a whole answer. Size 0: s is none, or not all of it.
@(private)
_decode_reply :: proc(s: string) -> (key: Key, size: int, known: bool) {
	if strings.has_prefix(s, REPLY_KIND) {
		end := len(REPLY_KIND)
		for end < len(s) && (s[end] >= '0' && s[end] <= '9' || s[end] == ';') do end += 1
		if end == len(s) do return
		return {name = .Reply, text = s[:end + 1]}, end + 1, s[end] == 'c'
	}
	if strings.has_prefix(s, REPLY_NAME) || strings.has_prefix(s, REPLY_PICTURE) {
		END :: "\x1b\\"
		end := strings.index(s, END)
		if end >= 0 do return {name = .Reply, text = s[:end]}, end + len(END), true
	}
	return
}

// _decode reads one key from the front of s. Size 0: s ends too early.
// Not known: the bytes are not a key and are skipped.
@(private)
_decode :: proc(s: string) -> (key: Key, size: int, known: bool) {
	if s[0] != 0x1b do return _decode_plain(s)
	if len(s) == 1 do return
	switch s[1] {
	case '[':
		return _decode_csi(s)
	case 'O':
		if len(s) < 3 do return
		key.name, known = _letter_name(s[2])
		return key, 3, known
	case 0x1b:
		return {name = .Escape}, 1, true
	}
	key, size, known = _decode_plain(s[1:])
	if size > 0 do size += 1
	key.mods += {.Alt}
	return
}

@(private)
_decode_plain :: proc(s: string) -> (key: Key, size: int, known: bool) {
	switch s[0] {
	case '\r', '\n':
		return {name = .Enter}, 1, true
	case '\t':
		return {name = .Tab}, 1, true
	case 0x7f, 0x08:
		return {name = .Backspace}, 1, true
	case 0x00:
		return {char = ' ', mods = {.Ctrl}}, 1, true
	case 0x01 ..= 0x1a:
		return {char = rune(s[0] + 'a' - 1), mods = {.Ctrl}}, 1, true
	case 0x1b ..= 0x1f:
		return {char = rune(s[0] + '@'), mods = {.Ctrl}}, 1, true
	}
	if !utf8.full_rune_in_string(s) do return
	r, n := utf8.decode_rune(s)
	return {char = r}, n, !(r == utf8.RUNE_ERROR && n == 1)
}

@(private)
_decode_csi :: proc(s: string) -> (key: Key, size: int, known: bool) {
	if strings.has_prefix(s, PASTE_START) {
		body := s[len(PASTE_START):]
		end := strings.index(body, PASTE_END)
		if end < 0 do return
		return {name = .Paste, text = body[:end]}, len(PASTE_START) + end + len(PASTE_END), true
	}
	final := 2
	for final < len(s) && (s[final] < 0x40 || s[final] > 0x7e) do final += 1
	if final == len(s) do return
	size = final + 1
	if s[2] == '<' {
		key, known = _decode_mouse(s[3:final], s[final])
		return
	}

	code, mods := _parameters(s[2:final])
	key.mods = mods
	switch s[final] {
	case 'u':
		key, known = _code_key(code, mods)
	case '~':
		known = true
		switch code {
		case 1, 7:
			key.name = .Home
		case 4, 8:
			key.name = .End
		case 3:
			key.name = .Delete
		case 5:
			key.name = .Page_Up
		case 6:
			key.name = .Page_Down
		case:
			known = false
		}
	case 'Z':
		key.name, known = .Tab, true
		key.mods += {.Shift}
	case:
		key.name, known = _letter_name(s[final])
	}
	return
}

// _decode_mouse reads "button;column;row", which count from 1. The buttons tzt
// has no use for are not known, nor are releases (final 'm') of others than
// the left one.
@(private)
_decode_mouse :: proc(s: string, final: u8) -> (key: Key, known: bool) {
	if final != 'M' && final != 'm' do return
	fields: [3]int
	rest := s
	for &field in fields {
		part := strings.split_iterator(&rest, ";") or_return
		field = strconv.parse_int(part, 10) or_return
	}
	button, col, row := fields[0], fields[1], fields[2]
	if rest != "" || col < 1 || row < 1 do return
	// A click with Ctrl or Alt means nothing, but one that has begun goes on
	// and ends whatever else is held down.
	HELD :: 4 | 8 | 16
	switch {
	case final == 'm':
		if button &~ HELD != 0 do return
		key.name = .Mouse_Release
	case button == 0:
		key.name = .Mouse_Click
	case button &~ HELD == 32:
		key.name = .Mouse_Drag
	case button == 64:
		key.name = .Mouse_Scroll_Up
	case button == 65:
		key.name = .Mouse_Scroll_Down
	case:
		return
	}
	key.row, key.col = row - 1, col - 1
	return key, true
}

// _parameters reads "code:… ; modifiers:…". A missing number counts as 1.
@(private)
_parameters :: proc(s: string) -> (code: int, mods: Mods) {
	fields := [2]int{1, 1}
	rest := s
	for &field in fields {
		part := strings.split_iterator(&rest, ";") or_break
		if colon := strings.index_byte(part, ':'); colon >= 0 do part = part[:colon]
		if n, ok := strconv.parse_int(part, 10); ok do field = n
	}
	code = fields[0]
	bits := max(fields[1] - 1, 0)
	if bits & 1 != 0 do mods += {.Shift}
	if bits & 2 != 0 do mods += {.Alt}
	if bits & 4 != 0 do mods += {.Ctrl}
	if bits & 8 != 0 do mods += {.Super}
	return
}

@(private)
_code_key :: proc(code: int, mods: Mods) -> (key: Key, known: bool) {
	key.mods = mods
	switch code {
	case 27:
		key.name = .Escape
	case 13:
		key.name = .Enter
	case 9:
		key.name = .Tab
	case 127:
		key.name = .Backspace
	case 57344 ..= 63743: // kitty's own numbers for keys tzt has no use for
		return {}, false
	case:
		if code < 32 || !utf8.valid_rune(rune(code)) do return {}, false
		key.char = rune(code)
	}
	return key, true
}

@(private)
_letter_name :: proc(final: u8) -> (name: Name, known: bool) {
	switch final {
	case 'A':
		return .Up, true
	case 'B':
		return .Down, true
	case 'C':
		return .Right, true
	case 'D':
		return .Left, true
	case 'H':
		return .Home, true
	case 'F':
		return .End, true
	}
	return .Char, false
}
