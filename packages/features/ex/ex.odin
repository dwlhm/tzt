package ex

// The ":" command line and its own commands.

import "core:strconv"
import "core:strings"
import "tzt:buffer"
import "tzt:editor"
import "tzt:layout"
import "tzt:rope"

add :: proc(e: ^editor.Editor) {
	editor.add_command(e, "command-line", {run = proc(e: ^editor.Editor, _: rawptr, _: string, _: bool) {
		editor.ask(e, ":", nil, submit)
	}})
	write := editor.Command {
		run = proc(e: ^editor.Editor, _: rawptr, path: string, force: bool) {
			editor.save(e, path, force)
		},
	}
	quit := editor.Command {
		run = proc(e: ^editor.Editor, _: rawptr, _: string, force: bool) {
			editor.quit(e, force)
		},
	}
	write_quit := editor.Command {
		run = proc(e: ^editor.Editor, _: rawptr, path: string, force: bool) {
			editor.save(e, path, force, quit = true)
		},
	}
	edit := editor.Command {
		run = proc(e: ^editor.Editor, _: rawptr, path: string, force: bool) {
			if path == "" {
				editor.reload(e, force)
			} else {
				editor.open(e, path)
			}
		},
	}
	editor.add_command(e, "w", write)
	editor.add_command(e, "write", write)
	editor.add_command(e, "q", quit)
	editor.add_command(e, "quit", quit)
	editor.add_command(e, "wq", write_quit)
	editor.add_command(e, "x", write_quit)
	editor.add_command(e, "e", edit)
	editor.add_command(e, "edit", edit)
}

@(private)
submit :: proc(e: ^editor.Editor, _: rawptr, text: string) {
	line := strings.trim_space(text)
	if line == "" do return
	if number, ok := strconv.parse_int(line, 10); ok {
		d := e.current
		target := clamp(number - 1, 0, layout.last_line(d.text))
		editor.move(d, layout.text_start(editor.flow(e, d), target))
		return
	}
	if whole, spec, is_sub := _sub_spec(line); is_sub {
		if spec == "" {
			editor.fail(e, "Bad substitute")
			return
		}
		_substitute(e, spec, whole)
		return
	}
	name, _, arguments := strings.partition(line, " ")
	force := strings.has_suffix(name, "!")
	editor.run(e, strings.trim_suffix(name, "!"), strings.trim_space(arguments), force)
}

@(private)
_sub_spec :: proc(line: string) -> (whole: bool, spec: string, ok: bool) {
	if strings.has_prefix(line, "%s") {
		rest := line[2:]
		if rest == "" || !_is_name_byte(rest[0]) do return true, rest, true
	}
	if strings.has_prefix(line, "s") {
		rest := line[1:]
		if rest == "" || !_is_name_byte(rest[0]) do return false, rest, true
	}
	return
}

@(private)
_is_name_byte :: proc(c: u8) -> bool {
	return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '_'
}

@(private)
Sub :: struct {
	pattern:     string,
	replacement: string,
	global:      bool,
	ignore_case: bool,
}

@(private)
_substitute :: proc(e: ^editor.Editor, spec: string, whole: bool) {
	sub, ok := _parse_sub(spec)
	if !ok {
		editor.fail(e, "Bad substitute: %s", spec)
		return
	}
	if sub.pattern == "" {
		editor.fail(e, "Bad substitute: empty pattern")
		return
	}
	d := e.current
	first, last := 0, layout.last_line(d.text)
	if !whole {
		first = rope.line_of(d.text, d.view.cursor)
		last = first
	}
	edits := make([dynamic]buffer.Edit, context.temp_allocator)
	nodes := make([dynamic]^rope.Node, context.temp_allocator)
	defer for n in nodes do rope.release(&e.pool, n)

	count := 0
	lines := 0
	for line in first ..= last {
		start := rope.line_start(d.text, line)
		end := rope.line_end(d.text, line)
		size := end - start
		buf := make([]u8, size, context.temp_allocator)
		rope.read(d.text, start, buf)
		matches := _matches(buf, sub.pattern, sub.global, sub.ignore_case)
		if len(matches) == 0 do continue
		lines += 1
		for m in matches {
			node := rope.from_bytes(&e.pool, transmute([]u8)sub.replacement)
			append(&nodes, node)
			append(&edits, buffer.Edit{start + m[0], start + m[1], node})
			count += 1
		}
	}
	if count == 0 {
		editor.fail(e, "Pattern not found: %s", sub.pattern)
		return
	}
	editor.change_all(e, edits[:], d.view.cursor)
	editor.say(e, "%d substitutions on %d lines", count, lines)
}

@(private)
_parse_sub :: proc(spec: string) -> (sub: Sub, ok: bool) {
	if len(spec) == 0 do return
	delim := spec[0]
	if delim == ' ' || delim == '\t' || delim == '\\' || _is_name_byte(delim) do return
	rest := spec[1:]
	pattern, rest2, ok2 := _take_until(rest, delim)
	if !ok2 do return
	replacement, rest3, ok3 := _take_until(rest2, delim)
	if !ok3 do return
	flags := rest3
	for i := 0; i < len(flags); i += 1 {
		switch flags[i] {
		case 'g': sub.global = true
		case 'i': sub.ignore_case = true
		case: return
		}
	}
	sub.pattern = pattern
	sub.replacement = replacement
	return sub, true
}

@(private)
_take_until :: proc(s: string, delim: u8) -> (part: string, rest: string, ok: bool) {
	b := strings.builder_make(context.temp_allocator)
	i := 0
	for i < len(s) {
		c := s[i]
		if c == '\\' && i + 1 < len(s) && s[i + 1] == delim {
			strings.write_byte(&b, delim)
			i += 2
			continue
		}
		if c == delim {
			return strings.to_string(b), s[i + 1:], true
		}
		strings.write_byte(&b, c)
		i += 1
	}
	return strings.to_string(b), "", true
}

@(private)
_matches :: proc(text: []u8, pattern: string, global, ignore_case: bool) -> [][2]int {
	out := make([dynamic][2]int, context.temp_allocator)
	pat := transmute([]u8)pattern
	if len(pat) == 0 do return out[:]
	at := 0
	for at <= len(text) {
		found, start, end := _find(text, pat, at, ignore_case)
		if !found do break
		append(&out, [2]int{start, end})
		if !global do break
		at = end if end > start else start + 1
		if start == len(text) do break
	}
	return out[:]
}

@(private)
_find :: proc(text: []u8, pat: []u8, from: int, ignore_case: bool) -> (found: bool, start, end: int) {
	if len(pat) == 0 || from > len(text) do return
	for i := from; i + len(pat) <= len(text); i += 1 {
		if _eq(text[i:i + len(pat)], pat, ignore_case) do return true, i, i + len(pat)
	}
	return
}

@(private)
_eq :: proc(a, b: []u8, ignore_case: bool) -> bool {
	if len(a) != len(b) do return false
	for i in 0 ..< len(a) {
		x, y := a[i], b[i]
		if ignore_case {
			x = _lower_ascii(x)
			y = _lower_ascii(y)
		}
		if x != y do return false
	}
	return true
}

@(private)
_lower_ascii :: proc(c: u8) -> u8 {
	if c >= 'A' && c <= 'Z' do return c + ('a' - 'A')
	return c
}
