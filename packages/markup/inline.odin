package markup

// What stands in a line of Markdown: emphasis, code and links. The marks
// themselves are not shown.

import "core:strings"
import "tzt:editor"

// REACH is how far the end of something is looked for.
@(private)
REACH :: 2000

@(private)
DEPTH_MAX :: 6

// put_inline styles the bytes [start, end) of text on top of base. swaps: marks
// may be hidden, because the lines are short enough.
put_inline :: proc(out: ^Out, text: string, theme: editor.Theme, start, end: int, base: editor.Style, swaps: bool, depth := 0) {
	if !swaps || depth > DEPTH_MAX {
		put_span(out, start, end, base)
		return
	}
	plain := start // what is before at and has no style yet
	for at := start; at < end; {
		c := text[at]
		size := 1
		switch c {
		case '\\':
			if at + 1 < end && _is_mark(text[at + 1]) {
				put_span(out, plain, at, base)
				put_swap(out, at, at + 1, "", {})
				plain = at + 1
				size = 2
			}
		case '`':
			size = _run(text, at, end)
			if close := _code_end(text, at + size, end, size); close >= 0 {
				from, to := at + size, close
				if to - from > 2 && text[from] == ' ' && text[to - 1] == ' ' && text[from:to] != " " {
					from += 1
					to -= 1
				}
				put_span(out, plain, at, base)
				put_swap(out, at, from, "", {})
				put_span(out, from, to, _with(base, theme.code))
				put_swap(out, to, close + size, "", {})
				plain = close + size
				size = plain - at
			}
		case '*', '_', '~':
			size = _run(text, at, end)
			if close := _emphasis_end(text, at, start, end, size); close >= 0 {
				put_span(out, plain, at, base)
				put_swap(out, at, at + size, "", {})
				put_inline(out, text, theme, at + size, close, _with(base, _emphasis(theme, c, size)), true, depth + 1)
				put_swap(out, close, close + size, "", {})
				plain = close + size
				size = plain - at
			}
		case '!', '[':
			open := at + 1 if c == '!' else at
			if open < end && text[open] == '[' do if label, close, ok := _link(text, open, end); ok {
				put_span(out, plain, at, base)
				style := _with(base, theme.link)
				put_swap(out, at, open + 1, "▣ " if c == '!' else "", style)
				if strings.contains(text[open + 1:label], "://") {
					// A text that looks like an address must not hide another one.
					put_span(out, open + 1, close, style)
				} else {
					put_inline(out, text, theme, open + 1, label, style, true, depth + 1)
					put_swap(out, label, close, "", {})
				}
				plain = close
				size = close - at
			}
		case 'h':
			rest := text[at:end]
			if (at == start || !_is_word(text[at - 1])) && (strings.has_prefix(rest, "https://") || strings.has_prefix(rest, "http://")) {
				size = strings.index_any(rest, " \t\n<>\"`|")
				if size < 0 do size = len(rest)
				size = len(strings.trim_right(rest[:size], ".,;:!?)]*_"))
				put_span(out, plain, at, base)
				put_span(out, at, at + size, _with(base, theme.link))
				plain = at + size
			}
		}
		at += max(size, 1)
	}
	put_span(out, plain, end, base)
}

@(private)
_is_mark :: proc(c: u8) -> bool {
	return strings.index_byte("\\`*_{}[]()#+-.!|~<>", c) >= 0
}

@(private)
_is_word :: proc(c: u8) -> bool {
	return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c >= 0x80
}

@(private)
_is_space :: proc(c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r'
}

// _run returns how often the byte at at is repeated there.
@(private)
_run :: proc(text: string, at, end: int) -> (count: int) {
	for at + count < end && text[at + count] == text[at] do count += 1
	return
}

@(private)
_code_end :: proc(text: string, from, end, size: int) -> int {
	limit := min(end, from + REACH)
	for at := from; at < limit; {
		if text[at] == '\n' do return -1 // hidden marks are for one line
		if text[at] != '`' {
			at += 1
			continue
		}
		count := _run(text, at, end)
		if count == size do return at
		at += count
	}
	return -1
}

@(private)
_emphasis :: proc(theme: editor.Theme,mark: u8, size: int) -> editor.Style {
	if mark == '~' do return theme.faint
	switch size {
	case 1: return {attrs = {.Italic}}
	case 2: return theme.strong
	}
	return _with(theme.strong, {attrs = {.Italic}})
}

// _emphasis_end returns where the marks end that close the size marks at at, or
// -1. Marks inside of words are often names, so _ does nothing there.
@(private)
_emphasis_end :: proc(text: string, at, start, end, size: int) -> int {
	mark := text[at]
	if size > 3 || mark == '~' && size != 2 do return -1
	from := at + size
	if from >= end || _is_space(text[from]) do return -1
	if mark == '_' && at > start && _is_word(text[at - 1]) do return -1
	limit := min(end, from + REACH)
	for i := from; i < limit; {
		switch text[i] {
		case '\\':
			i += 2
			continue
		case '`':
			count := _run(text, i, end)
			close := _code_end(text, i + count, end, count)
			i = close + count if close >= 0 else i + count
			continue
		case mark:
			count := _run(text, i, end)
			closes := !_is_space(text[i - 1]) && (mark != '_' || i + count >= end || !_is_word(text[i + count]))
			if count == size && closes do return i
			i += count
			continue
		}
		i += 1
	}
	return -1
}

// _link takes "[label](address)" apart, which starts at open. label is where
// the label ends and close is behind all of it.
@(private)
_link :: proc(text: string, open, end: int) -> (label, close: int, ok: bool) {
	limit := min(end, open + REACH)
	depth := 0
	label = -1
	for i := open; i < limit; i += 1 {
		if text[i] == '\n' do return
		if text[i] == '\\' {
			i += 1
			continue
		}
		if text[i] == '[' do depth += 1
		if text[i] == ']' {
			depth -= 1
			if depth == 0 {
				label = i
				break
			}
		}
	}
	if label <= open + 1 || label + 1 >= limit || text[label + 1] != '(' do return
	depth = 0
	for i in label + 1 ..< limit {
		switch text[i] {
		case '\n': return
		case '(': depth += 1
		case ')':
			depth -= 1
			if depth == 0 do return label, i + 1, true
		}
	}
	return
}
