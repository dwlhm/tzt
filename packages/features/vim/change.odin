package vim

// Changes that are one key on the text itself: r, ~, gc, > and J.

import "core:path/filepath"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"
import "tzt:buffer"
import "tzt:editor"
import "tzt:glyph"
import "tzt:layout"
import "tzt:rope"

@(private)
REPLACE_MAX :: 10_000

// SHIFT_LINES bounds how many lines >, J, gc and a block touch in one key press.
@(private)
SHIFT_LINES :: 2000

// COMMENT_SCAN_MAX bounds the indentation gc reads in one key press.
@(private)
COMMENT_SCAN_MAX :: 1 << 18

@(private)
_replace_characters :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, char: rune) {
	d := e.current
	start, end := d.view.cursor, d.view.cursor
	stop := line_end(t, line_of(t, start))
	count := _count(v)
	if v.mode != .Normal {
		start, end, _ = _selected(e, v, t)
		if v.mode == .Visual_Line || line_of(t, start) != line_of(t, max(end - 1, start)) || end - start > REPLACE_MAX {
			editor.fail(e, "r works on one line at a time")
			return
		}
		count = 0
		for at := start; at < end; at = after(t, at) do count += 1
	} else {
		if count > REPLACE_MAX do return
		for _ in 0 ..< count {
			if end >= stop do return
			end = after(t, end)
		}
	}
	bytes, size := utf8.encode_rune(char)
	replacement := strings.repeat(string(bytes[:size]), 1 if char == '\n' else count, context.temp_allocator)
	if !editor.insert(e, start, end, replacement) do return
	editor.move(d, start if v.mode != .Normal else glyph.prev(d.text, d.view.cursor))
	_set_mode(e, v, .Normal)
}

@(private)
_toggle_case :: proc(e: ^editor.Editor, t: ^Text, start, end: int) {
	size := min(end - start, REPLACE_MAX)
	bytes := make([]u8, size, context.temp_allocator)
	b := strings.builder_make(context.temp_allocator)
	for rest := string(rope.read(t.flow.text, start, bytes)); len(rest) > 0; {
		r, n := utf8.decode_rune(rest)
		switch {
		case r == utf8.RUNE_ERROR:
			strings.write_string(&b, rest[:n])
		case unicode.is_upper(r):
			strings.write_rune(&b, unicode.to_lower(r))
		case:
			strings.write_rune(&b, unicode.to_upper(r))
		}
		rest = rest[n:]
	}
	editor.insert(e, start, start + size, strings.to_string(b))
}

@(private)
_few_lines :: proc(e: ^editor.Editor, first, last: int) -> bool {
	if last - first < SHIFT_LINES do return true
	editor.fail(e, "Too many lines at once (at most %d)", SHIFT_LINES)
	return false
}

@(private)
_comment_token :: proc(path: string) -> string {
	switch filepath.ext(path) {
	case ".py", ".sh", ".bash", ".zsh", ".nix", ".toml", ".yaml", ".yml":
		return "#"
	case ".lua", ".sql", ".hs":
		return "--"
	}
	return "//"
}

// _toggle_comment uncomments the lines if all of them are comments, and else
// comments them where the least indented one starts. Blank lines do not count
// and stay as they are.
@(private)
_toggle_comment :: proc(e: ^editor.Editor, t: ^Text, first, last, cursor: int) {
	if !_few_lines(e, first, last) do return
	starts_with :: proc(b: ^Bytes, at: int, token: string) -> bool {
		for i in 0 ..< len(token) do if byte_at(b, at + i) != token[i] do return false
		return true
	}
	Line :: struct {
		start, text: int, // text: after the indentation
	}
	token := _comment_token(e.current.path)
	b := Bytes{text = t.flow.text}
	filled := make([dynamic]Line, context.temp_allocator)
	indent, commented, left := max(int), true, COMMENT_SCAN_MAX
	for line in first ..= last {
		start, end := layout.text_start(t.flow, line), line_end(t, line)
		at := start
		blanks: for ; at < end; at += 1 {
			switch byte_at(&b, at) {
			case ' ', '\t', '\r':
			case:
				break blanks
			}
			if left == 0 {
				editor.fail(e, "Too much indentation to look through")
				return
			}
			left -= 1
		}
		if at == end do continue
		append(&filled, Line{start, at})
		indent = min(indent, at - start)
		commented &&= starts_with(&b, at, token)
	}
	if len(filled) == 0 {
		editor.move(e.current, cursor)
		return
	}

	node := rope.from_bytes(&e.pool, transmute([]u8)strings.concatenate({token, " "}, context.temp_allocator))
	defer rope.release(&e.pool, node)
	edits := make([]buffer.Edit, len(filled), context.temp_allocator)
	for line, i in filled {
		if commented {
			end := line.text + len(token)
			edits[i] = {line.text, end + int(byte_at(&b, end) == ' '), nil}
		} else {
			edits[i] = {line.start + indent, line.start + indent, node}
		}
	}
	editor.change_all(e, edits, min(cursor, filled[0].text))
}

@(private)
_shift :: proc(e: ^editor.Editor, t: ^Text, first, last: int, right: bool) {
	if !_few_lines(e, first, last) do return
	unit := _indent_unit(e, t, first)
	node := rope.from_bytes(&e.pool, transmute([]u8)unit)
	defer rope.release(&e.pool, node)
	edits := make([dynamic]buffer.Edit, context.temp_allocator)
	for line in first ..= last {
		start := layout.text_start(t.flow, line)
		text_from := first_nonblank(t, line)
		if right {
			if line_end(t, line) > start do append(&edits, buffer.Edit{start, start, node})
			continue
		}
		b := Bytes{text = t.flow.text}
		end := start
		for end < text_from && end - start < len(unit) && byte_at(&b, end) == ' ' do end += 1
		if end == start && end < text_from do end += 1 // a tab
		if end > start do append(&edits, buffer.Edit{start, end, nil})
	}
	if len(edits) > 0 do editor.change_all(e, edits[:], e.current.view.cursor)
	now := text_of(e)
	editor.move(e.current, first_nonblank(&now, first))
}

@(private)
SPACES :: "                "

// _indent_unit is one step of indentation as configured or as nearby lines have it.
@(private)
_indent_unit :: proc(e: ^editor.Editor, t: ^Text, line: int) -> string {
	spaces := SPACES
	if e.options.expand_tab {
		w := clamp(e.options.tab_width, 1, len(SPACES))
		return spaces[:w]
	}
	NEAR :: 100
	b := Bytes{text = t.flow.text}
	smallest := len(SPACES) + 1
	for near in max(line - NEAR, 0) ..= min(line + NEAR, layout.last_line(t.flow.text)) {
		start := layout.text_start(t.flow, near)
		if start >= rope.length(t.flow.text) do break
		if byte_at(&b, start) == '\t' do return "\t"
		width := 0
		for width < smallest && start + width < line_end(t, near) && byte_at(&b, start + width) == ' ' do width += 1
		if width >= 2 do smallest = min(smallest, width)
	}
	return spaces[:smallest] if smallest <= len(SPACES) else "\t"
}

@(private)
_join :: proc(e: ^editor.Editor, t: ^Text, first, last: int) {
	if last - first > SHIFT_LINES {
		editor.fail(e, "Too many lines at once (at most %d)", SHIFT_LINES)
		return
	}
	space := rope.from_bytes(&e.pool, {' '})
	defer rope.release(&e.pool, space)
	edits := make([dynamic]buffer.Edit, context.temp_allocator)
	b := Bytes{text = t.flow.text}
	cursor := e.current.view.cursor
	removed := 0
	for line in first ..< last {
		start, end := line_end(t, line), first_nonblank(t, line + 1)
		bare := end == line_end(t, line + 1) || byte_at(&b, end) == ')' || start == layout.text_start(t.flow, line)
		cursor = start - removed
		removed += end - start - int(!bare)
		append(&edits, buffer.Edit{start, end, nil if bare else space})
	}
	if len(edits) > 0 do editor.change_all(e, edits[:], cursor)
}
