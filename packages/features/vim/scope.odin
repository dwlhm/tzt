package vim

// Local lexical scope scanner for common-convention structural editing:
//   af / if  — around / inside enclosing function (brace or indentation)
//   aa / ia  — around / inside function argument / parameter
//   ]f / [f  — jump to next / previous function header
//
// Strictly local and on-demand (bounded window, zero persistent memory,
// zero steady-state CPU overhead).

import "base:runtime"
import "core:path/filepath"
import "core:strings"
import "tzt:layout"
import "tzt:rope"

@(private)
SCOPE_WINDOW :: 32 * 1024

@(private)
ARG_WINDOW :: 4 * 1024

@(private)
JUMP_SCAN :: 128 * 1024

@(private)
_Scope_Kind :: enum {
	Braces,
	Indent,
}

@(private)
_scope_kind :: proc(path: string) -> (kind: _Scope_Kind, hash_comment: bool) {
	switch filepath.ext(path) {
	case ".py", ".nim", ".yaml", ".yml":
		return .Indent, true
	case ".sh", ".bash", ".zsh", ".rb", ".nix", ".toml":
		return .Braces, true
	}
	return .Braces, false
}

@(private)
Scope_Target :: enum {
	Function,
	Type_Decl,
	Control,
}

// _scope_object returns the byte range of the enclosing scope (af/if, ac/ic, ao/io).
@(private)
_scope_object :: proc(t: ^Text, path: string, from: int, target: Scope_Target, around: bool) -> (start, end: int, kind: Kind, ok: bool) {
	scope, hash_comment := _scope_kind(path)
	if scope == .Indent {
		return _indent_scope(t, from, target, around)
	}
	return _brace_scope(t, from, target, around, hash_comment)
}

// _indent_scope finds the enclosing indentation block matching target.
@(private)
_indent_scope :: proc(t: ^Text, from: int, target: Scope_Target, around: bool) -> (start, end: int, kind: Kind, ok: bool) {
	text := t.flow.text
	cur_line := line_of(t, from)
	last_ln := layout.last_line(text)

	header_line := -1
	header_indent := 0
	cur_indent, cur_blank := _line_indent(t, cur_line)

	if !cur_blank && _is_indent_target(t, cur_line, target) {
		header_line = cur_line
		header_indent = cur_indent
	} else {
		min_indent := cur_indent if !cur_blank else max(int)
		scanned := 0
		for ln := cur_line - 1; ln >= 0 && scanned < SCOPE_WINDOW; ln -= 1 {
			ls, le := rope.line_start(text, ln), rope.line_end(text, ln)
			scanned += le - ls + 1
			ind, blank := _line_indent(t, ln)
			if blank do continue
			if ind < min_indent {
				min_indent = ind
				if _is_indent_target(t, ln, target) {
					header_line = ln
					header_indent = ind
					break
				}
			}
		}
	}
	if header_line < 0 do return

	body_start := header_line + 1
	body_end := _body_end(t, header_line, header_indent, last_ln, SCOPE_WINDOW)
	if around {
		return layout.text_start(t.flow, header_line), rope.line_end(text, body_end), .Linewise, true
	}
	if body_end < body_start do return
	return layout.text_start(t.flow, body_start), rope.line_end(text, body_end), .Linewise, true
}

// _body_end returns the last line, up to last, of what is indented more than
// indent below header, or header when nothing is. It reads about window bytes.
@(private)
_body_end :: proc(t: ^Text, header, indent, last, window: int) -> int {
	end := header
	scanned := 0
	for ln := header + 1; ln <= last && scanned < window; ln += 1 {
		scanned += rope.line_end(t.flow.text, ln) - rope.line_start(t.flow.text, ln) + 1
		ind, blank := _line_indent(t, ln)
		if blank do continue
		if ind <= indent do break
		end = ln
	}
	return end
}

@(private)
_line_indent :: proc(t: ^Text, line: int) -> (indent: int, blank: bool) {
	text := t.flow.text
	ls, le := rope.line_start(text, line), rope.line_end(text, line)
	buf: [256]u8
	slice := rope.read(text, ls, buf[:min(le - ls, len(buf))])
	for b in slice {
		if b == ' ' {
			indent += 1
		} else if b == '\t' {
			indent += 4
		} else if b == '#' {
			return indent, true
		} else {
			return indent, false
		}
	}
	return indent, true
}

@(private)
_is_indent_target :: proc(t: ^Text, line: int, target: Scope_Target) -> bool {
	text := t.flow.text
	ls, le := rope.line_start(text, line), rope.line_end(text, line)
	buf: [256]u8
	raw := string(rope.read(text, ls, buf[:min(le - ls, len(buf))]))
	trimmed := strings.trim_left_space(raw)
	switch target {
	case .Function:
		return strings.has_prefix(trimmed, "def ") || strings.has_prefix(trimmed, "async def ") || strings.has_prefix(trimmed, "proc ")
	case .Type_Decl:
		return strings.has_prefix(trimmed, "class ")
	case .Control:
		return(
			strings.has_prefix(trimmed, "if ") ||
			strings.has_prefix(trimmed, "elif ") ||
			strings.has_prefix(trimmed, "else:") ||
			strings.has_prefix(trimmed, "for ") ||
			strings.has_prefix(trimmed, "while ") ||
			strings.has_prefix(trimmed, "match ") ||
			strings.has_prefix(trimmed, "try:") ||
			strings.has_prefix(trimmed, "except") ||
			strings.has_prefix(trimmed, "with ") \
		)
	}
	return false
}

@(private)
_Brace_Pair :: struct {
	open, close, depth: int,
}

@(private)
_read_line_window :: proc(text: ^rope.Node, lo, hi: int) -> (win_start: int, buf: []u8) {
	size := rope.length(text)
	win_start = rope.line_start(text, rope.line_of(text, max(0, lo)))
	win_end := rope.line_end(text, rope.line_of(text, min(size, hi)))
	if win_end <= win_start do return win_start, nil
	return win_start, rope.read(text, win_start, make([]u8, win_end - win_start, context.temp_allocator))
}

@(private)
_scan_brace_pairs :: proc(buf: []u8, hash_comment: bool) -> [dynamic]_Brace_Pair {
	stack := make([dynamic]int, 0, 32, context.temp_allocator)
	pairs := make([dynamic]_Brace_Pair, 0, 64, context.temp_allocator)
	for i := 0; i < len(buf); i += 1 {
		if next, skipped := _skip_trivia(buf, i, hash_comment); skipped {
			i = next - 1
			continue
		}
		if buf[i] == '{' {
			append(&stack, i)
		} else if buf[i] == '}' && len(stack) > 0 {
			open := pop(&stack)
			append(&pairs, _Brace_Pair{open = open, close = i, depth = len(stack)})
		}
	}
	return pairs
}

// _brace_scope finds the enclosing brace-delimited block matching target around from.
@(private)
_brace_scope :: proc(t: ^Text, from: int, target: Scope_Target, around, hash_comment: bool) -> (start, end: int, kind: Kind, ok: bool) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	text := t.flow.text
	if rope.length(text) == 0 do return

	win_start, buf := _read_line_window(text, from - SCOPE_WINDOW, from + SCOPE_WINDOW)
	if len(buf) == 0 do return
	rel_from := clamp(from - win_start, 0, len(buf))
	pairs := _scan_brace_pairs(buf, hash_comment)

	cur_line_start := _buf_line_start(buf, rel_from)
	cur_line_end := _buf_line_end(buf, rel_from)
	best := -1
	best_depth := max(int)

	for p, idx in pairs {
		hdr_start := _brace_header_start(buf, p.open)
		covers := (hdr_start <= rel_from && rel_from <= p.close) || (hdr_start >= cur_line_start && p.open <= cur_line_end)
		if !covers do continue
		if !_is_brace_target(buf, hdr_start, p.open, target) do continue
		// Prefer innermost function if nested, but ignore non-function blocks (already filtered above).
		if best < 0 || p.depth > best_depth || (p.depth == best_depth && p.open > pairs[best].open) {
			best = idx
			best_depth = p.depth
		}
	}
	if best < 0 do return

	chosen := pairs[best]
	hdr_start := win_start + _brace_header_start(buf, chosen.open)
	open_pos := win_start + chosen.open
	close_pos := win_start + chosen.close

	multiline := rope.line_of(text, open_pos) < rope.line_of(text, close_pos)
	if around {
		if multiline {
			return hdr_start, rope.line_end(text, rope.line_of(text, close_pos)), .Linewise, true
		}
		return hdr_start, close_pos + 1, .Exclusive, true
	}
	if !multiline {
		return open_pos + 1, close_pos, .Exclusive, true
	}
	open_line := rope.line_of(text, open_pos)
	close_line := rope.line_of(text, close_pos)
	if close_line <= open_line + 1 do return open_pos + 1, close_pos, .Exclusive, true
	return layout.text_start(t.flow, open_line + 1), rope.line_end(text, close_line - 1), .Linewise, true
}

// _argument_object returns the byte range of the argument under/near from (aa / ia).
@(private)
_argument_object :: proc(t: ^Text, path: string, from: int, around: bool) -> (start, end: int, kind: Kind, ok: bool) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	_, hash_comment := _scope_kind(path)
	text := t.flow.text
	size := rope.length(text)
	if size == 0 do return

	win_start := max(0, from - ARG_WINDOW)
	win_end := min(size, from + ARG_WINDOW)
	if win_end <= win_start do return
	buf := rope.read(text, win_start, make([]u8, win_end - win_start, context.temp_allocator))
	rel_from := clamp(from - win_start, 0, len(buf))

	// Find innermost enclosing (...) around rel_from.
	stack := make([dynamic]int, 0, 16, context.temp_allocator)
	open_idx, close_idx := -1, -1
	i := 0
	for i < len(buf) {
		if next, skipped := _skip_trivia(buf, i, hash_comment); skipped {
			i = next
			continue
		}
		switch buf[i] {
		case '(':
			append(&stack, i)
		case ')':
			if len(stack) > 0 {
				op := pop(&stack)
				if op <= rel_from && rel_from <= i {
					if open_idx < 0 || op > open_idx {
						open_idx = op
						close_idx = i
					}
				}
			}
		}
		i += 1
	}
	if open_idx < 0 || close_idx <= open_idx + 1 do return

	// Split top-level commas inside (open_idx, close_idx).
	Arg_Span :: struct {
		raw_start, raw_end: int,
	}
	args := make([dynamic]Arg_Span, 0, 8, context.temp_allocator)
	depth := 0
	seg_start := open_idx + 1
	i = open_idx + 1
	for i < close_idx {
		if next, skipped := _skip_trivia(buf, i, hash_comment); skipped {
			i = next
			continue
		}
		switch buf[i] {
		case '(', '[', '{':
			depth += 1
		case ')', ']', '}':
			if depth > 0 do depth -= 1
		case ',':
			if depth == 0 {
				append(&args, Arg_Span{seg_start, i})
				seg_start = i + 1
			}
		}
		i += 1
	}
	append(&args, Arg_Span{seg_start, close_idx})

	// Pick the argument containing rel_from.
	pick := -1
	for a, idx in args {
		if rel_from >= a.raw_start && rel_from <= a.raw_end {
			pick = idx
			break
		}
	}
	if pick < 0 do pick = 0 if rel_from == open_idx else len(args) - 1

	chosen := args[pick]
	trim_s, trim_e := _trim_ws(buf, chosen.raw_start, chosen.raw_end)
	if trim_s >= trim_e do return

	if !around {
		return win_start + trim_s, win_start + trim_e, .Exclusive, true
	}
	if len(args) == 1 {
		return win_start + trim_s, win_start + trim_e, .Exclusive, true
	}
	if pick + 1 < len(args) {
		// Include trailing comma and spaces before next argument.
		next_s, _ := _trim_ws(buf, args[pick + 1].raw_start, args[pick + 1].raw_end)
		return win_start + trim_s, win_start + next_s, .Exclusive, true
	}
	// Last argument: include preceding comma and spaces after previous argument.
	_, prev_e := _trim_ws(buf, args[pick - 1].raw_start, args[pick - 1].raw_end)
	return win_start + prev_e, win_start + trim_e, .Exclusive, true
}

// scope_jump moves forward (]f/]c) or backward ([f/[c) by count headers.
@(private)
scope_jump :: proc(t: ^Text, path: string, from: int, target: Scope_Target, forward: bool, count: int) -> Motion {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	scope, hash_comment := _scope_kind(path)
	text := t.flow.text
	size := rope.length(text)
	if size == 0 do return {at = from, kind = .Exclusive}

	cur_line := line_of(t, from)
	last_ln := layout.last_line(text)
	found_line := -1
	remaining := max(count, 1)

	if scope == .Indent {
		scanned := 0
		if forward {
			for ln := cur_line + 1; ln <= last_ln && scanned < JUMP_SCAN; ln += 1 {
				scanned += rope.line_end(text, ln) - rope.line_start(text, ln) + 1
				if _is_indent_target(t, ln, target) {
					found_line = ln
					remaining -= 1
					if remaining == 0 do break
				}
			}
		} else {
			for ln := cur_line - 1; ln >= 0 && scanned < JUMP_SCAN; ln -= 1 {
				scanned += rope.line_end(text, ln) - rope.line_start(text, ln) + 1
				if _is_indent_target(t, ln, target) {
					found_line = ln
					remaining -= 1
					if remaining == 0 do break
				}
			}
		}
	} else {
		win_start, buf := _read_line_window(text, from - (0 if forward else JUMP_SCAN), from + (JUMP_SCAN if forward else 0))
		if len(buf) > 0 {
			pairs := _scan_brace_pairs(buf, hash_comment)
			// Sort/collect unique header lines by opening brace position.
			headers := make([dynamic]int, 0, len(pairs), context.temp_allocator)
			for p in pairs {
				hdr := _brace_header_start(buf, p.open)
				if !_is_brace_target(buf, hdr, p.open, target) do continue
				ln := rope.line_of(text, win_start + hdr)
				if (forward && ln > cur_line) || (!forward && ln < cur_line) {
					append(&headers, ln)
				}
			}
			// Deduplicate and order by proximity to cur_line.
			for i := 1; i < len(headers); i += 1 {
				v := headers[i]
				j := i - 1
				for j >= 0 && headers[j] > v {
					headers[j + 1] = headers[j]
					j -= 1
				}
				headers[j + 1] = v
			}
			last_seen := -1
			if forward {
				for ln in headers {
					if ln == last_seen do continue
					last_seen = ln
					found_line = ln
					remaining -= 1
					if remaining == 0 do break
				}
			} else {
				for idx := len(headers) - 1; idx >= 0; idx -= 1 {
					ln := headers[idx]
					if ln == last_seen do continue
					last_seen = ln
					found_line = ln
					remaining -= 1
					if remaining == 0 do break
				}
			}
		}
	}

	if found_line < 0 do return {at = from, kind = .Exclusive}
	return {at = first_nonblank(t, found_line), kind = .Linewise, jump = true}
}

// _skip_trivia skips string literals and comments starting at buf[i].
@(private)
_skip_trivia :: proc(buf: []u8, i: int, hash_comment: bool) -> (next: int, skipped: bool) {
	n := len(buf)
	b := buf[i]
	if b == '/' && i + 1 < n && buf[i + 1] == '/' {
		j := i + 2
		for j < n && buf[j] != '\n' do j += 1
		return j, true
	}
	if b == '/' && i + 1 < n && buf[i + 1] == '*' {
		j := i + 2
		for j + 1 < n && !(buf[j] == '*' && buf[j + 1] == '/') do j += 1
		return min(j + 2, n), true
	}
	if hash_comment && b == '#' {
		j := i + 1
		for j < n && buf[j] != '\n' do j += 1
		return j, true
	}
	if b == '"' || b == '\'' || b == '`' {
		j := i + 1
		for j < n {
			if buf[j] == '\\' && b != '`' && j + 1 < n {
				j += 2
				continue
			}
			if buf[j] == b do return j + 1, true
			if buf[j] == '\n' && b != '`' do return j, true
			j += 1
		}
		return n, true
	}
	return i, false
}

@(private)
_buf_line_start :: proc(buf: []u8, at: int) -> int {
	i := min(at, len(buf))
	for i > 0 && buf[i - 1] != '\n' do i -= 1
	return i
}

@(private)
_buf_line_end :: proc(buf: []u8, at: int) -> int {
	i := min(at, len(buf))
	for i < len(buf) && buf[i] != '\n' do i += 1
	return i
}

@(private)
_trim_ws :: proc(buf: []u8, s, e: int) -> (int, int) {
	a, b := s, e
	for a < b && (buf[a] == ' ' || buf[a] == '\t' || buf[a] == '\n' || buf[a] == '\r') do a += 1
	for b > a && (buf[b - 1] == ' ' || buf[b - 1] == '\t' || buf[b - 1] == '\n' || buf[b - 1] == '\r') do b -= 1
	return a, b
}

// _brace_header_start finds the start of the header line belonging to '{' at open.
@(private)
_brace_header_start :: proc(buf: []u8, open: int) -> int {
	ls := _buf_line_start(buf, open)
	// If '{' is on its own line (Allman style) or after multi-line signature, step up.
	a, b := _trim_ws(buf, ls, open)
	if a == b && ls > 0 {
		ls = _buf_line_start(buf, ls - 1)
	}
	// If header line starts with ')' or closing params, walk up to matching signature start.
	for step := 0; step < 8 && ls > 0; step += 1 {
		ta, tb := _trim_ws(buf, ls, _buf_line_end(buf, ls))
		if ta < tb && (buf[ta] == ')' || buf[ta] == ',' || strings.has_prefix(string(buf[ta:tb]), "->")) {
			ls = _buf_line_start(buf, ls - 1)
			continue
		}
		break
	}
	return ls
}

// _is_brace_func_header decides by common convention whether [hdr_start, open)
// looks like a function definition (and not a control-flow or type block).
@(private)
_is_brace_target :: proc(buf: []u8, hdr_start, open: int, target: Scope_Target) -> bool {
	if open <= hdr_start do return false
	header := strings.trim_space(string(buf[hdr_start:open]))
	if len(header) == 0 do return false

	first_word := header
	for ch, i in header {
		if !((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ch == '_') {
			first_word = header[:i]
			break
		}
	}
	is_ctrl := false
	switch first_word {
	case "if", "else", "for", "while", "switch", "match", "catch", "try", "do", "select", "loop", "defer", "when":
		is_ctrl = true
	}
	is_type := first_word == "struct" || first_word == "enum" || first_word == "union" || first_word == "class" ||
		first_word == "interface" || first_word == "trait" || first_word == "impl" || first_word == "type" ||
		((strings.contains(header, "struct") || strings.contains(header, "enum") || strings.contains(header, "union")) &&
			!strings.contains(header, "proc") && !strings.contains(header, "fn ") && !strings.contains(header, "func "))

	switch target {
	case .Control:
		return is_ctrl
	case .Type_Decl:
		return is_type
	case .Function:
		if is_ctrl || is_type || first_word == "unsafe" do return false
		if strings.contains(header, "proc") || strings.contains(header, "fn ") || strings.contains(header, "func ") || strings.contains(header, "function") {
			return true
		}
		return strings.contains(header, "(") && strings.contains(header, ")")
	}
	return false
}

// expand_selection finds the smallest structural range strictly larger than [cur_start, cur_end).
@(private)
expand_selection :: proc(t: ^Text, path: string, cur_start, cur_end: int) -> (best_start, best_end: int, ok: bool) {
	Cand :: struct {
		ch:     rune,
		around: bool,
	}
	CANDS := [?]Cand {
		{'w', false}, {'a', false}, {'a', true},
		{'"', false}, {'"', true}, {'\'', false}, {'\'', true},
		{'(', false}, {'(', true}, {'[', false}, {'[', true}, {'{', false}, {'{', true},
		{'o', false}, {'o', true}, {'f', false}, {'f', true}, {'c', false}, {'c', true},
	}
	cur_len := cur_end - cur_start
	best_len := max(int)
	for cand in CANDS {
		s, e, _, found := object(t, path, cur_start, cand.ch, cand.around)
		if !found || s > cur_start || e < cur_end || e - s <= cur_len do continue
		if e - s < best_len {
			best_start, best_end, best_len, ok = s, e, e - s, true
		}
	}
	total := rope.length(t.flow.text)
	if !ok && total > cur_len {
		return 0, total, true
	}
	return
}
