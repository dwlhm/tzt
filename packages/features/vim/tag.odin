package vim

// Elements of HTML, XML and the like: <a href="x">text</a>. Local and on
// demand like the scopes, for it and at.

import "base:runtime"
import "core:strings"
import "tzt:layout"

// TAG_WINDOW is how far to each side of the cursor elements are looked for.
@(private)
TAG_WINDOW :: 64 * 1024

// Element is <a …>text</a>: the bytes [start, end), with [inner, inner_end)
// between the two tags.
@(private)
Element :: struct {
	start, inner, inner_end, end: int,
}

// _element returns the element around from, or with count the count-th one.
@(private)
_element :: proc(t: ^Text, from, count: int) -> (element: Element, ok: bool) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	// Like in Vim, the indentation belongs to what follows it.
	line := line_of(t, from)
	at := max(from, first_nonblank(t, line)) if from >= layout.text_start(t.flow, line) else from
	start, buf := _read_line_window(t.flow.text, at - TAG_WINDOW, at + TAG_WINDOW)
	at -= start

	Open :: struct {
		start, end: int,
		name:       string,
	}
	stack := make([dynamic]Open, context.temp_allocator)
	left := count
	for i := 0; i < len(buf); {
		if buf[i] != '<' {
			i += 1
			continue
		}
		name, end, kind := _read_tag(buf, i)
		switch kind {
		case .None:
		case .Open:
			append(&stack, Open{i, end, name})
		case .Close:
			// What was opened inside and never closed, like <br>, does not count.
			for n := len(stack) - 1; n >= 0; n -= 1 {
				open := stack[n]
				if !strings.equal_fold(open.name, name) do continue
				resize(&stack, n)
				if open.start > at || at >= end do break
				left -= 1
				if left == 0 do return {start + open.start, start + open.end, start + i, start + end}, true
				break
			}
		}
		i = end
	}
	return
}

@(private)
Tag_Kind :: enum {
	None, // a comment, <a/>, or no tag at all
	Open,
	Close,
}

// _read_tag reads what starts with the < at from, and where to go on.
@(private)
_read_tag :: proc(buf: []u8, from: int) -> (name: string, end: int, kind: Tag_Kind) {
	if strings.has_prefix(string(buf[from:]), "<!--") {
		size := strings.index(string(buf[from:]), "-->")
		return "", len(buf) if size < 0 else from + size + 3, .None
	}
	kind = .Open
	i := from + 1
	if i < len(buf) && buf[i] == '/' {
		kind = .Close
		i += 1
	}
	first := i
	for i < len(buf) && _is_tag_byte(buf[i], i == first) do i += 1
	if i == first do return "", from + 1, .None
	name = string(buf[first:i])
	quote: u8
	for ; i < len(buf); i += 1 {
		c := buf[i]
		switch {
		case quote != 0:
			if c == quote do quote = 0
		case c == '"' || c == '\'':
			quote = c
		case c == '<':
			return "", i, .None
		case c == '>':
			if buf[i - 1] == '/' do kind = .None
			return name, i + 1, kind
		}
	}
	return "", from + 1, .None
}

@(private)
_is_tag_byte :: proc(c: u8, first: bool) -> bool {
	switch c {
	case 'a' ..= 'z', 'A' ..= 'Z', '_', 0x80 ..= 0xff:
		return true
	case '0' ..= '9', '-', '.', ':':
		return !first
	}
	return false
}
