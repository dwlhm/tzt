package ex

// The ":" command line and its own commands.

import "base:runtime"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "tzt:buffer"
import "tzt:disk"
import "tzt:editor"
import "tzt:layout"
import "tzt:pattern"
import "tzt:rope"

// Matching an expression takes memory in proportion to the line.
@(private)
EXPRESSION_LINE_MAX :: 1024 * 1024

add :: proc(e: ^editor.Editor) {
	editor.add_command(e, "command-line", {run = proc(e: ^editor.Editor, _: rawptr, _: string, _: bool) {
		editor.ask(e, ":", nil, submit, complete)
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

// Choice is what all candidates that start with typed have in common.
@(private)
Choice :: struct {
	typed:  string,
	common: string,
	count:  int,
}

@(private)
_offer :: proc(c: ^Choice, candidate: string) {
	if !strings.has_prefix(candidate, c.typed) do return
	c.count += 1
	if c.count == 1 {
		c.common = strings.clone(candidate, context.temp_allocator)
		return
	}
	same := 0
	for same < min(len(c.common), len(candidate)) && c.common[same] == candidate[same] do same += 1
	// Not in the middle of a character.
	for same > 0 && same < len(c.common) && c.common[same] & 0xC0 == 0x80 do same -= 1
	c.common = c.common[:same]
}

@(private)
complete :: proc(e: ^editor.Editor, _: rawptr, text: string) -> string {
	line := strings.trim_left_space(text)
	name, space, arguments := strings.partition(line, " ")
	choice := Choice{typed = line}
	if space == "" {
		for command in e.commands do _offer(&choice, command)
	} else {
		if !_takes_path(strings.trim_suffix(name, "!")) do return ""
		path := strings.trim_left_space(arguments)
		slash := strings.last_index_byte(path, '/') + 1
		choice.typed = path[slash:]
		_offer_entries(&choice, path[:slash])
	}
	if choice.count == 0 do return ""
	return strings.concatenate({strings.trim_suffix(text, choice.typed), choice.common}, context.temp_allocator)
}

@(private)
_takes_path :: proc(command: string) -> bool {
	switch command {
	case "e", "edit", "w", "write", "wq", "x", "sp", "split", "vsp", "vsplit":
		return true
	}
	return false
}

// _offer_entries offers what is in directory, which is "" or ends with a
// slash. Hidden entries are offered once their dot is typed.
@(private)
_offer_entries :: proc(c: ^Choice, directory: string) {
	dir := posix.opendir(disk.c_path(directory if directory != "" else "."))
	if dir == nil do return
	defer posix.closedir(dir)
	for entry := posix.readdir(dir); entry != nil; entry = posix.readdir(dir) {
		name := string(cstring(&entry.d_name[0]))
		if name == "." || name == ".." do continue
		if name[0] == '.' && c.typed == "" do continue
		_offer(c, name)
	}
	if c.count != 1 do return
	info: posix.stat_t
	full := strings.concatenate({directory, c.common}, context.temp_allocator)
	if posix.stat(disk.c_path(full), &info) == .OK && posix.S_ISDIR(info.st_mode) {
		c.common = strings.concatenate({c.common, "/"}, context.temp_allocator)
	}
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
	expression: Maybe(pattern.Expression)
	if pattern.is_expression(sub.pattern) {
		compiled, problem := pattern.compile_expression(sub.pattern, sub.ignore_case)
		if problem != "" {
			editor.fail(e, "Bad pattern %s: %s", sub.pattern, problem)
			return
		}
		expression = compiled
	}
	defer if compiled, valid := expression.?; valid do pattern.free_expression(compiled)

	d := e.current
	flow := editor.flow(e, d)
	first, last := 0, layout.last_line(d.text)
	if !whole {
		first = rope.line_of(d.text, d.view.cursor)
		last = first
	}
	edits := make([dynamic]buffer.Edit)
	defer delete(edits)
	nodes := make([dynamic]^rope.Node)
	defer delete(nodes)
	defer for n in nodes do rope.release(&e.pool, n)

	b: rope.Builder
	building := false
	edit_start := 0
	edit_end := 0
	defer if building do rope.release(&e.pool, rope.builder_finish(&b))

	count := 0
	lines := 0
	for line in first ..= last {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		// The margin of a line is not text the person sees.
		start := layout.text_start(flow, line)
		end := rope.line_end(d.text, line)
		size := end - start
		if expression != nil && size > EXPRESSION_LINE_MAX {
			editor.fail(e, "Line %d is too long for an expression; nothing was changed", line + 1)
			return
		}
		buf := make([]u8, size, context.temp_allocator)
		rope.read(d.text, start, buf)
		matches := _matches(buf, sub, expression)
		if len(matches) == 0 do continue
		lines += 1

		// Coalesce nearby matches into one packed rope.Builder edit, while
		// splitting across large unchanged gaps so sparse matches don't copy
		// megabytes of untouched text.
		if building && start - edit_end > 2 * rope.LEAF_MAX {
			node := rope.builder_finish(&b)
			append(&nodes, node)
			append(&edits, buffer.Edit{edit_start, edit_end, node})
			building = false
		}
		if !building {
			rope.builder_init(&b, &e.pool)
			building = true
			edit_start = start
		} else if start > edit_end {
			_append_rope_range(&b, d.text, edit_end, start)
		}

		prev := 0
		for m in matches {
			if m[0] > prev do rope.builder_append(&b, buf[prev:m[0]])
			rope.builder_append(&b, _expand(sub.replacement, buf[m[0]:m[1]]))
			prev = m[1]
			count += 1
		}
		if prev < len(buf) do rope.builder_append(&b, buf[prev:])
		edit_end = end
	}
	if count == 0 {
		editor.fail(e, "Pattern not found: %s", sub.pattern)
		return
	}
	if building {
		node := rope.builder_finish(&b)
		building = false
		append(&nodes, node)
		append(&edits, buffer.Edit{edit_start, edit_end, node})
	}
	editor.change_all(e, edits[:], d.view.cursor)
	editor.say(e, "%d substitutions on %d lines", count, lines)
}

@(private)
_append_rope_range :: proc(b: ^rope.Builder, text: ^rope.Node, start, end: int) {
	for at := start; at < end; {
		chunk, chunk_start := rope.chunk_at(text, at)
		if len(chunk) == 0 do break
		from := at - chunk_start
		take := min(len(chunk) - from, end - at)
		rope.builder_append(b, chunk[from:from + take])
		at += take
	}
}

@(private)
_parse_sub :: proc(spec: string) -> (sub: Sub, ok: bool) {
	if len(spec) == 0 do return
	delim := spec[0]
	if delim == ' ' || delim == '\t' || delim == '\\' || _is_name_byte(delim) do return
	rest := spec[1:]
	pattern_str, rest2, ok2 := _take_until(rest, delim, pattern.EXPRESSION_BYTES)
	if !ok2 do return
	replacement, rest3, ok3 := _take_until(rest2, delim, WHOLE_MATCH)
	if !ok3 do return
	flags := rest3
	for i := 0; i < len(flags); i += 1 {
		switch flags[i] {
		case 'g': sub.global = true
		case 'i': sub.ignore_case = true
		case: return
		}
	}
	sub.pattern = pattern_str
	sub.replacement = replacement
	return sub, true
}

// WHOLE_MATCH in a replacement stands for the matched text.
@(private)
WHOLE_MATCH :: "&"

// _expand puts matched in place of every & in replacement. \& is a plain &,
// and \\ a plain backslash.
@(private)
_expand :: proc(replacement: string, matched: []u8) -> []u8 {
	b := strings.builder_make(context.temp_allocator)
	for i := 0; i < len(replacement); i += 1 {
		escaped := strings.has_prefix(replacement[i:], `\&`) || strings.has_prefix(replacement[i:], `\\`)
		if escaped do i += 1
		if !escaped && replacement[i] == WHOLE_MATCH[0] {
			strings.write_bytes(&b, matched)
		} else {
			strings.write_byte(&b, replacement[i])
		}
	}
	return b.buf[:]
}

// _take_until returns s up to delim. A backslash before delim is dropped,
// unless delim is one of special and would get its meaning back.
@(private)
_take_until :: proc(s: string, delim: u8, special: string) -> (part: string, rest: string, ok: bool) {
	b := strings.builder_make(context.temp_allocator)
	keep := strings.index_byte(special, delim) >= 0
	i := 0
	for i < len(s) {
		c := s[i]
		if c == '\\' && i + 1 < len(s) {
			if s[i + 1] != delim || keep do strings.write_byte(&b, c)
			strings.write_byte(&b, s[i + 1])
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
_matches :: proc(text: []u8, sub: Sub, expression: Maybe(pattern.Expression)) -> [][2]int {
	out := make([dynamic][2]int, context.temp_allocator)
	if compiled, ok := expression.?; ok {
		walk := pattern.matches(compiled, string(text))
		for found in pattern.next_match(&walk) {
			append(&out, found)
			if !sub.global do break
		}
		return out[:]
	}
	pat := transmute([]u8)sub.pattern
	if len(pat) == 0 do return out[:]
	at := 0
	for at <= len(text) {
		found, start, end := _find(text, pat, at, sub.ignore_case)
		if !found do break
		append(&out, [2]int{start, end})
		if !sub.global do break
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
