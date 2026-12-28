package vim

// Brackets and quotes that come in twos while typing.

import "core:path/filepath"
import "core:strings"
import "tzt:editor"
import "tzt:keys"
import "tzt:layout"
import "tzt:rope"

// Pair is what a key does to a pair of brackets or quotes. It is recorded with
// the key: . and macros press the key again and decide nothing anew, so they
// type the same text wherever they do it.
@(private)
Pair :: enum u8 {
	None,
	Open, // ( types ), too
	Step, // ) goes over the one that is there
	Erase, // both ends of an empty pair
	Block, // Enter between { and } leaves a line in between
}

// QUOTE_SCAN bounds how much of a line is searched for an open quote.
@(private)
QUOTE_SCAN :: 4096

@(private)
_closer_of :: proc(c: rune) -> rune {
	switch c {
	case '(':
		return ')'
	case '[':
		return ']'
	case '{':
		return '}'
	case '"', '\'', '`':
		return c
	}
	return 0
}

// _is_paired tells whether at is between both ends of an empty pair.
@(private)
_is_paired :: proc(b: ^Bytes, at, first, end: int) -> bool {
	if at <= first || at >= end do return false
	closer := _closer_of(rune(byte_at(b, at - 1)))
	return closer != 0 && rune(byte_at(b, at)) == closer
}

// _pair decides what act, or key when act is None, does to pairs at at.
@(private)
_pair :: proc(e: ^editor.Editor, t: ^Text, at: int, act: Act, key: keys.Key) -> Pair {
	if !e.options.auto_pair || key.name == .Paste do return .None
	line := line_of(t, at)
	first, end := layout.text_start(t.flow, line), line_end(t, line)
	b := Bytes{text = t.flow.text}
	#partial switch act {
	case .Erase:
		return .Erase if _is_paired(&b, at, first, end) else .None
	case .New_Line:
		if !_is_paired(&b, at, first, end) || _is_quote(byte_at(&b, at)) do return .None
		return .Block
	case .None:
	case:
		return .None
	}

	c := key.char
	next: u8 = byte_at(&b, at) if at < end else ' '
	switch c {
	case ')', ']', '}':
		return .Step if rune(next) == c else .None
	case '"', '\'', '`':
		if rune(next) == c do return .Step
	case '(', '[', '{':
	case:
		return .None
	}
	switch next {
	case ' ', '\t', '\r', ')', ']', '}', ',', ';', ':', '.', '>', '=':
	case:
		return .None
	}
	if _closer_of(c) != c do return .Open

	if c == '\'' && _has_lone_quotes(e.current.path) do return .None
	if at > first {
		before := byte_at(&b, at - 1)
		if rune(before) == c || before == '\\' || class_at(t, back(t, at), false) == .Word do return .None
	}
	// Here it closes a string that is open.
	open := false
	from := max(first, at - QUOTE_SCAN)
	text := rope.read(t.flow.text, from, make([]u8, at - from, context.temp_allocator))
	for i := 0; i < len(text); i += 1 {
		if text[i] == '\\' do i += 1
		else if rune(text[i]) == c do open = !open
	}
	return .None if open else .Open
}

@(private)
_is_quote :: proc(c: u8) -> bool {
	return c == '"' || c == '\'' || c == '`'
}

// _has_lone_quotes tells whether ' is mostly something else than a quote.
@(private)
_has_lone_quotes :: proc(path: string) -> bool {
	switch filepath.ext(path) {
	case ".rs", ".lisp", ".el", ".clj", ".cljs", ".scm", ".rkt", ".ml", ".mli", ".hs":
		return true
	}
	return false
}

// _pair_typing is what pair does at at. It is not ok where it does not fit,
// which happens when a key is pressed again in another place.
@(private)
_pair_typing :: proc(e: ^editor.Editor, t: ^Text, at: int, pair: Pair, key: keys.Key) -> (typing: Typing, ok: bool) {
	line := line_of(t, at)
	first, end := layout.text_start(t.flow, line), line_end(t, line)
	b := Bytes{text = t.flow.text}
	switch pair {
	case .None:
	case .Open:
		text := make([]u8, 2, context.temp_allocator)
		text[0], text[1] = u8(key.char), u8(_closer_of(key.char))
		return {at, at, string(text), 1}, true
	case .Step:
		// Nothing is typed: the text stays as it is and the cursor moves.
		return {at, at, "", 1}, at < end && rune(byte_at(&b, at)) == key.char
	case .Erase:
		return {start = at - 1, end = at + 1}, _is_paired(&b, at, first, end)
	case .Block:
		if !_is_paired(&b, at, first, end) do return
		inside := _line_break(e, t, at, first_nonblank(t, line))
		indent := _indent(t, line, min(first_nonblank(t, line), at))
		return {at, at, strings.concatenate({inside, "\n", indent}, context.temp_allocator), len(inside)}, true
	}
	return
}
