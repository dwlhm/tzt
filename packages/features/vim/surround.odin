package vim

// What stands around a text: brackets, quotes and tags. After vim-surround:
// ys puts them there, cs changes them, ds takes them away, S is for a selection.

import "core:strings"
import "core:unicode/utf8"
import "tzt:editor"
import "tzt:glyph"
import "tzt:keys"
import "tzt:layout"
import "tzt:rope"

// SURROUND is the operator of ys while it waits for what to surround.
@(private)
SURROUND :: 's'

@(private)
TAG_NAME_MAX :: 1024

// Surround is what is known of a command that is still being typed.
@(private)
Surround :: struct {
	range: Range, // ys: what to surround
	kind:  Kind,
	old:   rune, // cs: what is there now, else 0
	count: int, // cs, ds: which one, counted outwards
	tag:   [dynamic]u8, // as typed so far
}

// _surround_key is the s after an operator.
@(private)
_surround_key :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text) {
	switch v.operator {
	case 'y':
		v.operator, v.op_count, v.count = SURROUND, _count(v), 0
	case 'c', 'd':
		if editor.refuses(e, e.current.view.cursor) {
			_reset(v)
			return
		}
		change := v.operator == 'c'
		count := _count(v) if v.count > 0 || v.op_count > 0 else 0
		_reset(v)
		v.count = count
		v.waiting = .Surround_Change if change else .Surround_Delete
	case SURROUND: // yss: the line without its indentation
		if editor.refuses(e, e.current.view.cursor) {
			_reset(v)
			return
		}
		line := line_of(t, e.current.view.cursor)
		last := layout.lines_from(t.flow, line, _count(v) - 1)
		_surround_range(e, v, t, first_nonblank(t, line), line_end(t, last), .Exclusive)
	case:
		_reset(v)
	}
}

// _surround_range takes what ys is to surround and waits for with what.
@(private)
_surround_range :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, start, end: int, kind: Kind) {
	start, end := start, end
	if kind == .Linewise {
		start = layout.text_start(t.flow, line_of(t, start))
		end = line_end(t, line_of(t, end))
	} else {
		// ysw does not take the space after the word along.
		b := Bytes{text = t.flow.text}
		for end > start && _is_blank_byte(byte_at(&b, end - 1)) do end -= 1
	}
	s := &v.surround
	s.range, s.kind, s.old = _range_of(e.current, start, end), kind, 0
	_reset(v)
	v.waiting = .Surround_With
}

@(private)
_is_blank_byte :: proc(c: u8) -> bool {
	return c == ' ' || c == '\t'
}

// _surround_waited takes the character that names what is, or will be, there.
@(private)
_surround_waited :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, waiting: Act, c: rune) {
	s := &v.surround
	if waiting != .Surround_With {
		if c >= '1' && c <= '9' || c == '0' && v.count > 0 { // ds2)
			v.count = min(v.count * 10 + int(c - '0'), 1_000)
			v.waiting = waiting
			return
		}
		s.old, s.count = c, clamp(v.count, 1, 1_000)
		_reset(v)
		if waiting == .Surround_Change do v.waiting = .Surround_With
		else do _surround_replace(e, t, s^, "", "")
		return
	}
	if c == 't' || c == '<' {
		v.waiting = .Surround_Tag
		clear(&s.tag)
		editor.say(e, "<")
		return
	}
	before, after, ok := _surround_pair(c)
	if !ok {
		editor.fail(e, "Nothing to surround with is called %c", c)
		_reset(v)
		return
	}
	_surround(e, v, t, before, after)
}

// _surround_tag_key takes the keys of a tag, which Enter or > ends. They are
// keys of the command like others, so . and macros have them.
@(private)
_surround_tag_key :: proc(e: ^editor.Editor, v: ^Vim, key: keys.Key) {
	s := &v.surround
	switch {
	case key.name == .Enter, key.name == .Char && key.mods == {} && key.char == '>':
	case key.name == .Backspace:
		if len(s.tag) == 0 {
			_reset(v)
			return
		}
		_, size := utf8.decode_last_rune(s.tag[:])
		resize(&s.tag, len(s.tag) - size)
		editor.say(e, "<%s", string(s.tag[:]))
		return
	case key.name == .Paste, key.name == .Char && key.mods == {}:
		bytes, size := utf8.encode_rune(key.char)
		text := key.text if key.name == .Paste else string(bytes[:size])
		for c in transmute([]u8)text do if c >= ' ' && c != 0x7f && len(s.tag) < TAG_NAME_MAX do append(&s.tag, c)
		editor.say(e, "<%s", string(s.tag[:]))
		return
	case:
		_reset(v)
		return
	}
	t := text_of(e)
	tag := strings.trim_space(string(s.tag[:]))
	name, _, _ := strings.partition(tag, " ")
	if !_is_tag_name(name) {
		editor.fail(e, "A tag needs a name")
		_reset(v)
		return
	}
	attributes := ""
	if s.old == 't' && key.name == .Enter && v.mode == .Normal {
		// Enter keeps the attributes that are there, > does not.
		if element, ok := _element(&t, e.current.view.cursor, s.count); ok do attributes = _attributes(&t, element)
	}
	before := strings.concatenate({"<", tag, attributes, ">"}, context.temp_allocator)
	_surround(e, v, &t, before, strings.concatenate({"</", name, ">"}, context.temp_allocator))
}

@(private)
_is_tag_name :: proc(name: string) -> bool {
	for c, i in transmute([]u8)name do if !_is_tag_byte(c, i == 0) do return false
	return name != ""
}

// _attributes returns what is behind the name in the first tag of element.
@(private)
_attributes :: proc(t: ^Text, element: Element) -> string {
	size := min(element.inner - element.start, TAG_WINDOW)
	tag := string(rope.read(t.flow.text, element.start, make([]u8, size, context.temp_allocator)))
	tag = strings.trim_suffix(tag, ">")
	space := strings.index_any(tag, " \t\r\n")
	return tag[space:] if space >= 0 else ""
}

// _surround puts before and after around what the command is about.
@(private)
_surround :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, before, after: string) {
	s := v.surround
	mode := v.mode
	defer _reset(v)
	if mode == .Normal && s.old != 0 {
		_surround_replace(e, t, s, before, after)
		return
	}
	if mode == .Visual_Block {
		block := _block(e, v, t)
		if !_few_lines(e, block.first, block.last) do return
		typings := make([dynamic]Typing, context.temp_allocator)
		for line in block.first ..= block.last {
			start, end := _block_range(t, block, line)
			if start < end do append(&typings, Typing{start = start, end = start, text = before}, Typing{start = end, end = end, text = after})
		}
		_set_mode(e, v, .Normal)
		if len(typings) > 0 do _apply_typing(e, typings[:])
		return
	}
	start, end: int
	kind := s.kind
	if mode == .Normal {
		ok: bool
		if start, end, ok = _range_now(e, s.range); !ok do return
	} else {
		start, end, kind = _selected(e, v, t)
		if kind == .Linewise do end = line_end(t, line_of(t, max(end - 1, start)))
		_set_mode(e, v, .Normal)
	}
	first, last := Typing{start = start, end = start, text = before}, Typing{start = end, end = end, text = after}
	if kind == .Linewise {
		// Whole lines get lines of their own around them.
		line := line_of(t, start)
		indent := _indent(t, line, first_nonblank(t, line))
		first.text = strings.concatenate({indent, strings.trim_right_space(before), "\n"}, context.temp_allocator)
		last.text = strings.concatenate({"\n", indent, strings.trim_left_space(after)}, context.temp_allocator)
		first.cursor = len(indent)
	}
	_apply_typing(e, {first, last})
}

// _surround_replace puts before and after in place of what is there now.
@(private)
_surround_replace :: proc(e: ^editor.Editor, t: ^Text, s: Surround, before, after: string) {
	x, ok := _surrounding(t, e.current.path, e.current.view.cursor, s.old, s.count)
	if !ok {
		editor.fail(e, "No %c around the cursor", s.old)
		return
	}
	if before == "" && x.start == x.inner do return // dsw: nothing is there
	_apply_typing(e, {{start = x.start, end = x.inner, text = before}, {start = x.inner_end, end = x.end, text = after}})
}

// _surrounding finds the count-th pair called c around from. An opening
// bracket stands for the blanks inside, too.
@(private)
_surrounding :: proc(t: ^Text, path: string, from: int, c: rune, count: int) -> (x: Element, ok: bool) {
	text := t.flow.text
	switch c {
	case 't':
		return _element(t, from, count)
	case 'w', 'W': // a word has nothing around it yet; cs can put something there
		start, end, _ := object(t, path, from, c, false) or_return
		return {start, start, end, end}, true
	case '"', '\'', '`':
		start, end, _ := _quoted(t, from, u8(c), false) or_return
		return {start - 1, start, end, end + 1}, true
	}
	name := c
	if c == 'r' do name = ']'
	if c == 'a' do name = '>'
	for pair in PAIRS {
		alias: rune = 'b' if pair[0] == '(' else 'B' if pair[0] == '{' else 0
		if name != rune(pair[0]) && name != rune(pair[1]) && name != alias do continue
		at := from
		for i in 0 ..< count {
			if i > 0 do at = x.start - 1
			if at < 0 do return x, false
			start, end, _ := _bracketed(text, at, pair, true) or_return
			x = {start, start + 1, end - 1, end}
		}
		if name == rune(pair[0]) {
			b := Bytes{text = text}
			for x.inner < x.inner_end && _is_blank_byte(byte_at(&b, x.inner)) do x.inner += 1
			for x.inner < x.inner_end && _is_blank_byte(byte_at(&b, x.inner_end - 1)) do x.inner_end -= 1
		}
		return x, true
	}
	if !_is_sign(c) do return
	// Any other sign, like * in *this*, is looked for in the line.
	line := line_of(t, from)
	open, close := from, from
	if from >= line_end(t, line) || !is_char(glyph.at(&t.reader, from), c) {
		open = find_char(t, from, {char = c, backward = true}, 1) or_return
		close = find_char(t, from, {char = c}, 1) or_return
	} else if before, found := find_char(t, from, {char = c, backward = true}, 1); found {
		open = before
	} else {
		close = find_char(t, from, {char = c}, 1) or_return
	}
	return {open, after(t, open), close, after(t, close)}, true
}

// _is_sign tells whether c is neither a letter, a digit nor a blank.
@(private)
_is_sign :: proc(c: rune) -> bool {
	switch c {
	case '!' ..= '/', ':' ..= '@', '[' ..= '`', '{' ..= '~':
		return true
	}
	return false
}

// _surround_pair returns what the key c puts around a text. An opening
// bracket comes with a blank inside.
@(private)
_surround_pair :: proc(c: rune) -> (before, after: string, ok: bool) {
	switch c {
	case '(': return "( ", " )", true
	case ')', 'b': return "(", ")", true
	case '{': return "{ ", " }", true
	case '}', 'B': return "{", "}", true
	case '[': return "[ ", " ]", true
	case ']', 'r': return "[", "]", true
	case '>', 'a': return "<", ">", true
	}
	if !_is_sign(c) do return
	bytes, size := utf8.encode_rune(c)
	before = strings.clone(string(bytes[:size]), context.temp_allocator)
	return before, before, true
}
