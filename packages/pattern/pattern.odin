package pattern

// Regular expressions shared across features (search and substitute).

import "base:runtime"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:text/regex"
import "core:text/regex/virtual_machine"
import "core:unicode/utf8"

Expression :: regex.Regular_Expression

// EXPRESSION_BYTES mean something other than themselves in an expression.
EXPRESSION_BYTES :: `\.+*?()[{|^$`

// More atoms than this never fit in a compiled program.
@(private)
MAX_ATOMS :: 32 * 1024

// is_expression tells whether pattern is more than plain text.
is_expression :: proc(pattern: string) -> bool {
	return strings.contains_any(pattern, EXPRESSION_BYTES)
}

// read returns what a pattern means that a person typed: an expression, or nil
// when it is plain text, is not a valid expression (so that "[foo" finds
// itself) or plain says so. A pattern without capitals also finds capitals:
// any_case. Free the expression with free_expression.
read :: proc(pattern: string, plain := false) -> (expression: Maybe(Expression), any_case: bool) {
	if !plain && is_expression(pattern) {
		any_case = !has_capital(pattern, true)
		if compiled, problem := compile_expression(pattern, any_case); problem == "" do return compiled, any_case
	}
	return nil, !has_capital(pattern, false)
}

// has_capital does not count the letter of an escape such as \S in an
// expression. Only ASCII letters count.
has_capital :: proc(pattern: string, expression: bool) -> bool {
	for i := 0; i < len(pattern); i += 1 {
		if expression && pattern[i] == '\\' {
			i += 1
		} else if pattern[i] >= 'A' && pattern[i] <= 'Z' {
			return true
		}
	}
	return false
}

// contains tells whether plain is in text. With any_case a small ASCII letter
// in plain also stands for the capital.
contains :: proc(text, plain: string, any_case: bool) -> bool {
	if !any_case do return strings.contains(text, plain)
	next: for i := 0; i + len(plain) <= len(text); i += 1 {
		for j in 0 ..< len(plain) {
			c := text[i + j]
			if c >= 'A' && c <= 'Z' do c += 'a' - 'A'
			if c != plain[j] do continue next
		}
		return true
	}
	return false
}

// compile_expression allocates with context.allocator; free the result with
// free_expression. When there is a problem there is nothing to free.
compile_expression :: proc(pattern: string, any_case: bool) -> (expression: Expression, problem: string) {
	translated: string
	translated, problem = _translate(pattern)
	if problem != "" do return
	// The optimizer turns `[^a]|b` into `[^ab]`.
	flags := regex.Flags{.Unicode, .No_Optimization}
	if any_case do flags += {.Case_Insensitive}
	err: regex.Error
	expression, err = regex.create(translated, flags)
	if err == nil do return
	_, too_large := err.(regex.Compiler_Error)
	return {}, "too large" if too_large else "misplaced operator or bad repeat count"
}

free_expression :: proc(expression: Expression) {
	regex.destroy(expression)
}

@(private)
Atom :: struct {
	start: int, // in the translated pattern, or -1: nothing to repeat
	atoms: int, // how many came before it
}

// _translate rewrites what core:text/regex reads differently from what was
// typed. It drops the rest after `)`, `\` at the end and `#`, takes `a|[` for
// `a|`, and matches as little as it can for {n,m}. No group is captured, as
// nothing uses groups and only a few are allowed.
@(private)
_translate :: proc(pattern: string) -> (translated, problem: string) {
	b := strings.builder_make(context.temp_allocator)
	groups := make([dynamic]Atom, context.temp_allocator)
	atom := Atom{-1, 0}
	atoms := 0
	for i := 0; i < len(pattern); {
		here := Atom{strings.builder_len(b), atoms}
		if max(here.start, atoms) > MAX_ATOMS do return "", "too large"
		c := pattern[i]
		size := 1
		atoms += 1
		switch c {
		case '\\':
			if i + 1 == len(pattern) do return "", `nothing after \`
			atom, size = here, 2
			strings.write_string(&b, pattern[i:i + size])
		case '[':
			atom, size = here, _class_size(pattern[i:])
			if size == 0 do return "", "[ without ]"
			class := pattern[i:i + size]
			if class == "[]" || class == "[^]" do return "", "empty []"
			strings.write_string(&b, class)
		case '(':
			append(&groups, here)
			atom.start = -1
			if strings.has_prefix(pattern[i:], "(?:") do size = 3
			strings.write_string(&b, "(?:")
		case ')':
			if len(groups) == 0 do return "", ") without ("
			atom = pop(&groups)
			strings.write_byte(&b, c)
		case '{':
			size = strings.index_byte(pattern[i:], '}') + 1
			if size == 0 do return "", "{ without }"
			if atom.start < 0 do return "", "nothing to repeat before {"
			most := _write_repeat(&b, atom.start, pattern[i + 1:i + size - 1])
			if most > MAX_ATOMS do return "", "too large"
			atoms = atom.atoms + (atoms - atom.atoms) * most
		case '#':
			atom = here
			strings.write_string(&b, `\#`)
		case:
			switch {
			case c == '|':
				atom.start = -1
			case c != '*' && c != '+' && c != '?' && !_continues_rune(c):
				atom = here
			}
			strings.write_byte(&b, c)
		}
		i += size
	}
	if len(groups) > 0 do return "", "( without )"
	return strings.to_string(b), ""
}

// _write_repeat repeats what was written from start on, and returns how often
// at most. A{n,m} becomes A{n}A{,m-n}; what is not a count is left for the
// compiler to refuse.
@(private)
_write_repeat :: proc(b: ^strings.Builder, start: int, counts: string) -> (most: int) {
	COUNT_DIGITS_MAX :: 9
	low_text, comma, high_text := strings.partition(counts, ",")
	if max(len(low_text), len(high_text)) > COUNT_DIGITS_MAX do return max(int)
	low, low_ok := strconv.parse_int(low_text, 10)
	high, high_ok := strconv.parse_int(high_text, 10)
	most = max(low, high, 1)
	switch {
	case !low_ok || !high_ok || low < 0 || high <= low:
		fmt.sbprintf(b, "{{%s%s%s}}", low_text, comma, high_text)
	case low == 0:
		fmt.sbprintf(b, "{{,%d}}", high)
	case:
		repeated := strings.clone(strings.to_string(b^)[start:], context.temp_allocator)
		resize(&b.buf, start)
		fmt.sbprintf(b, "(?:%s{{%d}}%s{{,%d}})", repeated, low, repeated, high - low)
	}
	return
}

// _class_size returns the size of the [class] text starts with, or 0.
@(private)
_class_size :: proc(text: string) -> int {
	for i := 1; i < len(text); i += 1 {
		if text[i] == '\\' {
			i += 1
		} else if text[i] == ']' {
			return i + 1
		}
	}
	return 0
}

@(private)
_continues_rune :: proc(c: u8) -> bool {
	return c & 0xC0 == 0x80
}

// Matches walks over the matches in text from left to right. They do not
// overlap, and an empty one never touches the one before.
Matches :: struct {
	expression: Expression,
	text:       string, // one line; ^ and $ are its ends
	at:         int, // where to look next; what is before it is still seen by ^ and \b
	last:       int, // where the match before ended
}

matches :: proc(expression: Expression, text: string, from := 0) -> Matches {
	at := from
	for at > 0 && at < len(text) && _continues_rune(text[at]) do at += 1
	return {expression, text, at, -1}
}

next_match :: proc(m: ^Matches) -> (found: [2]int, ok: bool) {
	for m.at <= len(m.text) {
		found = _match(m) or_return
		m.at = found[1]
		empty := found[0] == found[1]
		if empty {
			_, size := utf8.decode_rune(m.text[m.at:])
			m.at += max(size, 1)
		}
		touches := empty && found[0] == m.last
		m.last = found[1]
		if !touches do return found, true
	}
	return
}

// _match runs the machine itself: regex.match only starts at the beginning of
// a text, and its iterator skips text after some matches.
@(private)
_match :: proc(m: ^Matches) -> (found: [2]int, ok: bool) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	context.allocator = context.temp_allocator
	machine := virtual_machine.create(m.expression.program, m.text)
	machine.class_data = m.expression.class_data
	machine.string_pointer = m.at
	if m.at > 0 do machine.current_rune = rune(m.text[m.at - 1]) // for \b, which is ASCII only
	saved := virtual_machine.run(&machine, true) or_return
	return {saved[0], saved[1]}, true
}
