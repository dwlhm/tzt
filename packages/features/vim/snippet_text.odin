package vim

// The grammar of snippets, as the Language Server Protocol and VS Code have
// it: $1 ${1:default} ${1|one,two|} $0 $NAME ${NAME:default} and \ before a
// sign that is meant as such. What does not fit it is text. Transformations,
// as in ${1/x/y/}, are read but not done.

import "core:fmt"
import "core:path/filepath"
import "core:strings"
import "tzt:editor"
import "tzt:layout"
import "tzt:rope"

@(private)
SNIPPET_DEPTH :: 32
@(private)
SNIPPET_STOPS :: 1000
@(private)
LINE_VARIABLE_MAX :: 4096

@(private)
Node :: struct {
	text:     string, // when it is no stop
	is_stop:  bool,
	id:       int, // counts the stops
	number:   int,
	children: []Node, // the default
	choices:  []string,
}

@(private)
Snippet_Reader :: struct {
	e:     ^editor.Editor,
	t:     ^Text,
	from:  int, // where the snippet goes
	body:  string,
	at:    int,
	depth: int,
	count: int, // of stops
	// Where a ${1: begins that nothing closes: text is read again behind it, and
	// must not find that out anew at every level. After many it is no snippet.
	unclosed: map[int]struct{},
}

@(private)
Snippet_Writer :: struct {
	using reader: Snippet_Reader,
	b:            strings.Builder,
	stops:        [dynamic]Stop,
	// The stop of each number that has the default; its others are mirrors.
	mains:        map[int]Node,
	line_break:   string, // with the indentation of the line it goes into
	unit:         string, // what a tab stands for
}

// snippet_text returns what body types at from in t, and its stops, counted
// from there. There is always a $0. Both are valid until temporary memory is
// freed.
@(private)
snippet_text :: proc(e: ^editor.Editor, t: ^Text, from: int, body: string) -> (text: string, stops: []Stop) {
	line := line_of(t, from)
	w := Snippet_Writer {
		reader     = {e = e, t = t, from = from, body = body},
		b          = strings.builder_make(context.temp_allocator),
		stops      = make([dynamic]Stop, context.temp_allocator),
		line_break = strings.concatenate({"\n", _indent(t, line, min(first_nonblank(t, line), from))}, context.temp_allocator),
		unit       = _indent_unit(e, t, line),
	}
	w.mains = make(map[int]Node, context.temp_allocator)
	w.unclosed = make(map[int]struct{}, context.temp_allocator)
	nodes, _ := _read_nodes(&w.reader, false)
	_find_mains(&w, nodes)
	_write_nodes(&w, nodes, -1, 0)
	if 0 not_in w.mains {
		end := strings.builder_len(w.b)
		append(&w.stops, Stop{start = end, end = end, parent = -1})
	}
	return strings.to_string(w.b), w.stops[:]
}

@(private)
_find_mains :: proc(w: ^Snippet_Writer, nodes: []Node) {
	for node in nodes do if node.is_stop {
		if main, known := w.mains[node.number]; !known || len(main.children) == 0 && len(node.children) > 0 do w.mains[node.number] = node
		_find_mains(w, node.children)
	}
}

@(private)
_write_nodes :: proc(w: ^Snippet_Writer, nodes: []Node, parent, depth: int) {
	for node in nodes {
		if !node.is_stop {
			for c in transmute([]u8)node.text {
				switch c {
				case '\r':
				case '\n':
					strings.write_string(&w.b, w.line_break)
				case '\t':
					strings.write_string(&w.b, w.unit)
				case:
					strings.write_byte(&w.b, c)
				}
			}
			continue
		}
		start := strings.builder_len(w.b)
		main := w.mains[node.number]
		index := len(w.stops)
		append(&w.stops, Stop{number = node.number, start = start, parent = parent, mirror = main.id != node.id, choices = node.choices})
		if main.id == node.id {
			_write_nodes(w, node.children, index, depth + 1)
		} else if depth < SNIPPET_DEPTH && !_is_open(w.stops[:], index, node.number) {
			// A mirror is text alone.
			count := len(w.stops)
			_write_nodes(w, main.children, index, depth + 1)
			resize(&w.stops, count)
		}
		w.stops[index].end = strings.builder_len(w.b)
	}
}

// _is_open tells whether the stop index is in another one of its number, whose
// default would never end.
@(private)
_is_open :: proc(stops: []Stop, index, number: int) -> bool {
	for at := stops[index].parent; at >= 0; at = stops[at].parent do if stops[at].number == number do return true
	return false
}

// _read_nodes reads up to the end or, nested, up to and with the closing }.
@(private)
_read_nodes :: proc(r: ^Snippet_Reader, nested: bool) -> (read: []Node, closed: bool) {
	nodes := make([dynamic]Node, context.temp_allocator)
	start := r.at
	text :: proc(r: ^Snippet_Reader, nodes: ^[dynamic]Node, start, end: int) {
		if start < end do append(nodes, Node{text = r.body[start:end]})
	}
	for r.at < len(r.body) {
		c := r.body[r.at]
		if c == '\\' && r.at + 1 < len(r.body) && _is_escaped(r.body[r.at + 1]) {
			text(r, &nodes, start, r.at)
			start = r.at + 1
			r.at += 2
			continue
		}
		if c == '}' && nested {
			text(r, &nodes, start, r.at)
			r.at += 1
			return nodes[:], true
		}
		if c != '$' {
			r.at += 1
			continue
		}
		dollar := r.at
		if stop, ok := _read_dollar(r); ok {
			text(r, &nodes, start, dollar)
			append(&nodes, ..stop)
			start = r.at
		} else {
			r.at = dollar + 1
		}
	}
	text(r, &nodes, start, len(r.body))
	return nodes[:], false
}

@(private)
_is_escaped :: proc(c: u8) -> bool {
	return c == '$' || c == '}' || c == '\\'
}

// _read_dollar reads what starts with the $ at r.at.
@(private)
_read_dollar :: proc(r: ^Snippet_Reader) -> (nodes: []Node, ok: bool) {
	r.at += 1
	braced := r.at < len(r.body) && r.body[r.at] == '{'
	if braced do r.at += 1
	start := r.at
	is_number := r.at < len(r.body) && r.body[r.at] >= '0' && r.body[r.at] <= '9'
	for r.at < len(r.body) {
		c := r.body[r.at]
		digit := c >= '0' && c <= '9'
		letter := c == '_' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z'
		if !digit && (is_number || !letter) do break
		r.at += 1
	}
	name := r.body[start:r.at]
	if name == "" || is_number && (len(name) > 6 || r.count >= SNIPPET_STOPS) do return

	children: []Node
	choices: []string
	if braced {
		if r.at >= len(r.body) do return
		c := r.body[r.at]
		r.at += 1
		switch c {
		case '}':
		case ':':
			if r.depth >= SNIPPET_DEPTH || start in r.unclosed || len(r.unclosed) >= SNIPPET_DEPTH do return
			closed: bool
			r.depth += 1
			children, closed = _read_nodes(r, true)
			r.depth -= 1
			if !closed {
				r.unclosed[start] = {}
				return
			}
		case '|':
			if !is_number do return
			choices = _read_choices(r) or_return
			first := make([]Node, 1, context.temp_allocator)
			first[0] = {text = choices[0]}
			children = first
		case '/':
			_skip_transform(r) or_return
		case:
			return
		}
	}
	if !is_number {
		value := _variable(r, name)
		if value == "" do return children, true
		nodes = make([]Node, 1, context.temp_allocator)
		nodes[0] = {text = value}
		return nodes, true
	}
	number := 0
	for c in name do number = number * 10 + int(c - '0')
	r.count += 1
	nodes = make([]Node, 1, context.temp_allocator)
	nodes[0] = {is_stop = true, id = r.count, number = number, children = children, choices = choices}
	return nodes, true
}

// _read_choices reads one,two|} with \ before a , | or \ that is meant as such.
@(private)
_read_choices :: proc(r: ^Snippet_Reader) -> (choices: []string, ok: bool) {
	list := make([dynamic]string, context.temp_allocator)
	b := strings.builder_make(context.temp_allocator)
	for r.at < len(r.body) {
		c := r.body[r.at]
		r.at += 1
		switch c {
		case '\\':
			if r.at < len(r.body) && (r.body[r.at] == ',' || r.body[r.at] == '|' || r.body[r.at] == '\\') {
				c = r.body[r.at]
				r.at += 1
			}
			strings.write_byte(&b, c)
		case ',', '|':
			append(&list, strings.clone(strings.to_string(b), context.temp_allocator))
			strings.builder_reset(&b)
			if c == ',' do continue
			if r.at >= len(r.body) || r.body[r.at] != '}' do return
			r.at += 1
			return list[:], true
		case '\n', '\r':
			return // a list of them has one on each row
		case:
			strings.write_byte(&b, c)
		}
	}
	return
}

// _skip_transform reads regex/replacement/options}, whose replacement may have
// ${1:…} in it.
@(private)
_skip_transform :: proc(r: ^Snippet_Reader) -> bool {
	slashes, depth := 0, 0
	for ; r.at < len(r.body); r.at += 1 {
		switch r.body[r.at] {
		case '\\':
			r.at += 1
		case '/':
			if depth == 0 do slashes += 1
		case '{':
			if slashes == 1 do depth += 1
		case '}':
			if slashes >= 2 && depth == 0 {
				r.at += 1
				return true
			}
			if depth > 0 do depth -= 1
		}
	}
	return false
}

// _variable returns "" for those there is nothing to say about.
@(private)
_variable :: proc(r: ^Snippet_Reader, name: string) -> string {
	d := r.e.current
	line := line_of(r.t, r.from)
	switch name {
	case "TM_CURRENT_LINE":
		start, end := layout.text_start(r.t.flow, line), line_end(r.t, line)
		return string(rope.read(d.text, start, make([]u8, min(end - start, LINE_VARIABLE_MAX), context.temp_allocator)))
	case "TM_CURRENT_WORD":
		return editor.word_at_cursor(d)
	case "TM_LINE_INDEX":
		return fmt.tprintf("%d", line)
	case "TM_LINE_NUMBER":
		return fmt.tprintf("%d", line + 1)
	case "TM_FILENAME":
		return filepath.base(d.path) if d.path != "" else ""
	case "TM_FILENAME_BASE":
		return filepath.stem(d.path) if d.path != "" else ""
	case "TM_DIRECTORY":
		return filepath.dir(d.path) if d.path != "" else ""
	case "TM_FILEPATH":
		return d.path
	}
	return ""
}
