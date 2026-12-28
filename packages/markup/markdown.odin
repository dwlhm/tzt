package markup

// The blocks of Markdown: what programs and people write in answers and notes,
// not all of CommonMark. What is not known here is shown as it is.

import "core:strings"
import "tzt:editor"

// _piece_end returns where the first piece of text ends: behind the empty lines
// after its first block, which is never inside of fenced code.
@(private)
_piece_end :: proc(text: string) -> int {
	fence := ""
	seen, blank := false, false
	for start := 0; start < len(text); {
		stop := strings.index_byte(text[start:], '\n')
		end := len(text) if stop < 0 else start + stop
		line := text[start:end]
		if fence != "" {
			if _closes(line, fence) do fence = ""
		} else if strings.trim_space(line) == "" {
			blank = seen
		} else {
			if blank do return start
			seen = true
			fence, _ = _opens(line)
		}
		start = end + 1
	}
	return len(text)
}

// _opens returns the fence that line starts, "" if none, and the language.
@(private)
_opens :: proc(line: string) -> (fence, language: string) {
	rest := strings.trim_left(line, " \t")
	if len(rest) < 3 || rest[0] != '`' && rest[0] != '~' do return
	n := 0
	for n < len(rest) && rest[n] == rest[0] do n += 1
	if n < 3 do return
	info := strings.trim_space(rest[n:])
	if rest[0] == '`' && strings.contains_rune(info, '`') do return // code in a line
	language, _, _ = strings.partition(info, " ")
	return rest[:n], strings.trim(language, "{}.")
}

@(private)
_closes :: proc(line, fence: string) -> bool {
	rest := strings.trim_space(line)
	return len(rest) >= len(fence) && strings.trim_left(rest, fence[:1]) == ""
}

@(private)
_is_blank :: proc(text: string, line: Line) -> bool {
	return strings.trim_space(text[line.start:line.end]) == ""
}

@(private)
Kind :: enum {
	Plain,
	Blank,
	Fence,
	Heading,
	Rule,
	Quote,
	Item,
}

@(private)
_kind_of :: proc(line: string) -> Kind {
	rest := strings.trim_left(line, " \t")
	if rest == "" do return .Blank
	if fence, _ := _opens(line); fence != "" do return .Fence
	switch rest[0] {
	case '#':
		n := len(rest) - len(strings.trim_left(rest, "#"))
		if n <= 6 && n < len(rest) && rest[n] == ' ' do return .Heading
	case '>':
		return .Quote
	case '-', '*', '_':
		marks := 0
		only := true
		for c in transmute([]u8)rest {
			if c == rest[0] do marks += 1
			else if c != ' ' && c != '\t' && c != '\r' do only = false
		}
		if only && marks >= 3 do return .Rule
	}
	if _marker(line) > 0 do return .Item
	return .Plain
}

// _marker returns how long the marker of a list item is, with the blanks around
// it; 0: line is none.
@(private)
_marker :: proc(line: string) -> int {
	at := len(line) - len(strings.trim_left(line, " \t"))
	if at >= len(line) do return 0
	switch line[at] {
	case '-', '*', '+':
		at += 1
	case '0' ..= '9':
		digits := at
		for at < len(line) && line[at] >= '0' && line[at] <= '9' do at += 1
		if at - digits > 9 || at >= len(line) || line[at] != '.' && line[at] != ')' do return 0
		at += 1
	case:
		return 0
	}
	return at + 1 if at < len(line) && line[at] == ' ' else 0
}

@(private)
_markdown :: proc(out: ^Out, text: string, look: Look) {
	lines := lines_of(text)
	theme := look.theme
	for i := 0; i < len(lines); {
		line := lines[i]
		body := text[line.start:line.end]
		kind := _kind_of(body)
		if (kind == .Plain || kind == .Item) && is_short(line) {
			if count := _table(out, text, lines, i, look); count > 0 {
				i += count
				continue
			}
		}
		if kind == .Plain && put_picture(out, text, line, i, look) {
			i += 1
			continue
		}
		switch kind {
		case .Blank:
			if look.indent != "" do put_frame(out, look, i, "", "", {})
			i += 1
		case .Fence:
			i = _fenced(out, text, lines, i, look)
		case .Heading:
			hashes := strings.index_byte(body, '#')
			level := len(body[hashes:]) - len(strings.trim_left(body[hashes:], "#"))
			put_frame(out, look, i, "", "", {})
			start := line.start + hashes + level + 1
			if is_short(line) do put_swap(out, line.start, start, "", {})
			put_inline(out, text, theme, start if is_short(line) else line.start, line.end, theme.heading, is_short(line))
			i += 1
			// The empty line below is where the line goes.
			if level <= 2 && i < len(lines) && _is_blank(text, lines[i]) {
				put_frame(out, look, i, "", "", theme.rule).fill = "─"
				i += 1
			}
		case .Rule:
			if is_short(line) {
				put_swap(out, line.start, line.end, "", {})
				put_frame(out, look, i, "", "", theme.rule).fill = "─"
			}
			i += 1
		case .Quote:
			i = _quoted(out, text, lines, i, look)
		case .Item, .Plain:
			i = _paragraph(out, text, lines, i, look)
		}
	}
}

// _paragraph shows a line and those that go on with it, with the marker of a
// list item before them. It returns the line after them.
@(private)
_paragraph :: proc(out: ^Out, text: string, lines: []Line, first: int, look: Look) -> int {
	next := first + 1
	for next < len(lines) && _kind_of(text[lines[next].start:lines[next].end]) == .Plain {
		if next + 1 < len(lines) {
			if _, table := _table_rule(text[lines[next + 1].start:lines[next + 1].end]); table do break
		}
		if _, _, picture := _picture_line(text, lines[next]); picture do break
		next += 1
	}
	line := lines[first]
	body := text[line.start:line.end]
	marker := _marker(body)
	short := true
	for l in lines[first:next] do short &&= is_short(l)
	start := line.start
	if marker > 0 && short {
		blanks := len(body) - len(strings.trim_left(body, " \t"))
		mark := line.start + blanks
		start = line.start + marker
		rest := body[marker:]
		box := len(rest) >= 4 && rest[0] == '[' && rest[2] == ']' && rest[3] == ' '
		switch {
		case box && rest[1] == ' ':
			put_swap(out, mark, start + 4, "☐ ", look.theme.faint)
			start += 4
		case box && (rest[1] == 'x' || rest[1] == 'X'):
			put_swap(out, mark, start + 4, "☑ ", look.theme.good)
			start += 4
		case marker - blanks == 2:
			put_swap(out, mark, mark + 1, "◦" if blanks >= 2 else "•", look.theme.theirs)
		case:
			put_span(out, mark, start, look.theme.theirs)
		}
	}
	for i in first ..< next {
		part := text[lines[i].start:lines[i].end]
		hang := marker if i == first else len(part) - len(strings.trim_left(part, " \t"))
		if hang > 0 || look.indent != "" do put_frame(out, look, i, "", strings.repeat(" ", hang, context.temp_allocator), {})
	}
	put_inline(out, text, look.theme, start, lines[next - 1].end, {}, short)
	return next
}

@(private)
_quoted :: proc(out: ^Out, text: string, lines: []Line, first: int, look: Look) -> int {
	line := lines[first]
	at, depth := line.start, 0
	for at < line.end && (text[at] == '>' || text[at] == ' ') {
		if text[at] == '>' do depth += 1
		else if at + 1 < line.end && text[at + 1] == ' ' do break // indented code
		at += 1
	}
	bars := strings.repeat("▎ ", depth, context.temp_allocator)
	style := editor.Style{fg = look.theme.faint.fg, attrs = {.Italic}}
	if is_short(line) {
		put_swap(out, line.start, at, "", {})
		put_frame(out, look, first, bars, bars, look.theme.rule)
	}
	put_inline(out, text, look.theme, at, line.end, style, is_short(line))
	return first + 1
}

// _fenced shows code in a box. The fences are its top and its bottom.
@(private)
_fenced :: proc(out: ^Out, text: string, lines: []Line, first: int, look: Look) -> int {
	line := lines[first]
	fence, language := _opens(text[line.start:line.end])
	end := first + 1
	for end < len(lines) && !_closes(text[lines[end].start:lines[end].end], fence) do end += 1
	theme := look.theme

	if is_short(line) {
		put_frame(out, look, first, "╭─", "", theme.rule).fill = "─"
		title := "" if language == "" else strings.concatenate({" ", language, " "}, context.temp_allocator)
		if language == DIAGRAMS && end < len(lines) {
			// In place of the picture stands why there is none.
			if problem := _diagram(out, text, lines, first, end, look); problem != "" {
				title = strings.concatenate({title, "· ", problem, " "}, context.temp_allocator)
			}
		}
		put_swap(out, line.start, line.end, title, theme.type_name)
	}
	for i in first + 1 ..< end do put_frame(out, look, i, "│ ", "│ ", theme.rule)
	if end > first + 1 {
		start, stop := lines[first + 1].start, lines[end - 1].end
		if language == "diff" {
			_differences(out, text, lines[first + 1:end], theme)
		} else if look.highlight.run != nil && stop - start <= HIGHLIGHT_MAX {
			from := len(out.spans)
			look.highlight.run(look.highlight.data, language, transmute([]u8)text[start:stop], &out.spans)
			for &span in out.spans[from:] {
				span.start += start
				span.end += start
			}
		}
	}
	if end == len(lines) do return end
	if is_short(lines[end]) {
		put_swap(out, lines[end].start, lines[end].end, "", {})
		put_frame(out, look, end, "╰─", "", theme.rule).fill = "─"
	}
	return end + 1
}

// HIGHLIGHT_MAX is how much code in one box gets colours: it is worked out
// again with every key typed in it.
@(private)
HIGHLIGHT_MAX :: 32 * 1024

@(private)
_differences :: proc(out: ^Out, text: string, lines: []Line, theme: editor.Theme) {
	for line in lines do if line.start < line.end do switch text[line.start] {
	case '+': put_span(out, line.start, line.end, theme.sign_add)
	case '-': put_span(out, line.start, line.end, theme.sign_delete)
	case '@': put_span(out, line.start, line.end, theme.type_name)
	}
}
