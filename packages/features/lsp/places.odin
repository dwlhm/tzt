package lsp

// Lists of places as text: `path:line: what is there`, one on each line, and
// Enter goes there.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:unicode/utf8"
import "tzt:disk"
import "tzt:editor"
import "tzt:layout"
import "tzt:rope"

@(private)
Place :: struct {
	path:     string,
	name:     string, // what the list calls it: path, or the end of path
	at:       Position,
	encoding: Encoding, // of at
	column:   Maybe(int), // the byte in its line; nil: it was not to be found
}

@(private)
List :: struct {
	base:   string, // borrowed; what is inside is named relative to it
	places: [dynamic]Place,
	text:   strings.Builder,
}

// List_State is what a list remembers of its lines, in case they are changed.
@(private)
List_State :: struct {
	places: [dynamic]Place,
}

@(private)
_make_list :: proc(base: string) -> List {
	return {base = base, text = strings.builder_make()}
}

@(private)
_free_list :: proc(list: ^List) {
	_free_places(&list.places)
	strings.builder_destroy(&list.text)
}

@(private)
_free_places :: proc(places: ^[dynamic]Place) {
	for place in places do delete(place.path)
	delete(places^)
}

// _add_place copies the path of place and gives it its name.
@(private)
_add_place :: proc(list: ^List, place: Place, what: string) {
	added := place
	added.path = strings.clone(place.path)
	added.name = added.path
	if list.base != "" && _inside(added.path, list.base) do added.name = strings.trim_prefix(added.path[len(strings.trim_suffix(list.base, "/")):], "/")
	if len(list.places) > 0 do strings.write_byte(&list.text, '\n')
	fmt.sbprintf(&list.text, "%s:%d: %s", added.name, added.at.line + 1, what)
	append(&list.places, added)
}

// _show_list shows list in a buffer called title and takes it over.
@(private)
_show_list :: proc(e: ^editor.Editor, title: string, list: ^List) -> bool {
	state := new_clone(List_State{list.places})
	list.places = {}
	source := editor.Source{forget = _forget_places, follow = _follow_place, dismissable = true, list = true}
	shown := editor.new_scratch(e, title, source, state, list.text.buf[:]) != nil
	_free_list(list)
	return shown
}

@(private)
_forget_places :: proc(raw: rawptr) {
	state := (^List_State)(raw)
	if state == nil do return
	_free_places(&state.places)
	free(state)
}

@(private)
_follow_place :: proc(raw: rawptr, _: string, line: string, number: int) -> editor.Follow_Target {
	state := (^List_State)(raw)
	if state == nil do return {}
	target :: proc(place: Place) -> editor.Follow_Target {
		return {path = place.path, line = place.at.line, column = place.column}
	}
	if number < len(state.places) && _names(line, state.places[number]) do return target(state.places[number])
	// Lines were deleted or moved.
	for place in state.places do if _names(line, place) do return target(place)
	return {}
}

@(private)
_names :: proc(line: string, place: Place) -> bool {
	if !strings.has_prefix(line, place.name) do return false
	rest := line[len(place.name):]
	if !strings.has_prefix(rest, ":") do return false
	number, _, _ := strings.partition(rest[1:], ":")
	n, ok := strconv.parse_int(number, 10)
	return ok && n == place.at.line + 1
}

@(private)
_cmd_references :: proc(_: ^editor.Editor, data: rawptr, _: string, _: bool) {
	s, f := _asked_about((^Client)(data), .References)
	if s == nil do return
	_ask_here(s, .References, fmt.tprintf(`{{%s,"context":{{"includeDeclaration":true}}}}`, _here_json(f)))
}

// _here_json returns the members that name the place of the cursor in f.
@(private)
_here_json :: proc(f: ^File) -> string {
	d := f.document
	line, column := _position(d.text, d.view.cursor, f.server.encoding)
	return fmt.tprintf(`"textDocument":{{"uri":"%s"}},"position":{{"line":%d,"character":%d}}`, _path_to_uri(f.path), line, column)
}

// _cmd_symbols lists the symbols of the file, or with a word those of the
// project that match it.
@(private)
_cmd_symbols :: proc(_: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	c := (^Client)(data)
	query := strings.trim_space(arguments)
	if query == "" {
		s, f := _asked_about(c, .Document_Symbols)
		if s != nil do _ask_here(s, .Document_Symbols, fmt.tprintf(`{{"textDocument":{{"uri":"%s"}}}}`, _path_to_uri(f.path)))
		return
	}
	// The project is that of the file, or from a list the one asked last.
	s := c.recent
	if f := c.files[c.e.current]; f != nil && f.server != nil do s = f.server
	if !_can_answer(c, s, .Workspace_Symbols, quiet = false) do return
	c.recent = s
	_ask_here(s, .Workspace_Symbols, fmt.tprintf(`{{"query":"%s"}}`, _escape_json(query)))
}

// List_Job makes a list of an answer. It may have to read many files.
@(private)
List_Job :: struct {
	using work: Work,
	e:        ^editor.Editor,
	asked:    Pending,
	incoming: ^Incoming, // holds result
	result:   json.Value,
	own:      string, // the path of the file asked about
	encoding: Encoding,
	open:    [dynamic]Open_Text,
	base:     string,
	list:     List,
	outside:  int, // places that are in no file
}

@(private)
Open_Text :: struct {
	path: string,
	text: ^rope.Node,
}

// _open_texts returns what is in the buffers now. What is typed but not saved
// counts, so they go before the disk.
@(private)
_open_texts :: proc(c: ^Client) -> [dynamic]Open_Text {
	open := make([dynamic]Open_Text, 0, len(c.files))
	for d, f in c.files do append(&open, Open_Text{strings.clone(f.path), rope.retain(d.text)})
	return open
}

@(private)
_free_open_texts :: proc(e: ^editor.Editor, open: ^[dynamic]Open_Text) {
	for entry in open {
		delete(entry.path)
		rope.release(&e.pool, entry.text)
	}
	delete(open^)
}

@(private)
LIST_TITLES := #partial [Kind]string {
	.References        = "[references]",
	.Document_Symbols  = "[symbols]",
	.Workspace_Symbols = "[symbols]",
}

// _list_answer takes over incoming, which holds result.
@(private)
_list_answer :: proc(s: ^Server, asked: Pending, result: json.Value, incoming: ^Incoming) {
	c := s.client
	job := new(List_Job)
	job.e, job.asked, job.incoming, job.result = c.e, asked, incoming, result
	job.own = strings.clone(asked.document.path)
	job.encoding = s.encoding
	job.base = strings.clone(c.cwd)
	job.open = _open_texts(c)
	_start_work(c, &job.work, job, _make_answer_list, _show_answer_list)
}

@(private)
_make_answer_list :: proc(data: rawptr) {
	job := (^List_Job)(data)
	job.list = _make_list(job.base)
	items, _ := job.result.(json.Array)
	if job.asked.kind == .References {
		_list_references(job, items)
	} else {
		_list_symbols(job, items, 0)
		_find_columns(job.list.places[:], job.open[:])
	}
}

@(private)
_show_answer_list :: proc(data: rawptr) {
	job := (^List_Job)(data)
	c := _end_work(&job.work)
	defer {
		_free_open_texts(job.e, &job.open)
		_free_list(&job.list)
		_free_incoming(job.incoming)
		delete(job.own)
		delete(job.base)
		free(job)
	}
	if c == nil || !_wanted(c, job.asked) do return
	what := "references" if job.asked.kind == .References else "symbols"
	count := len(job.list.places)
	skipped := fmt.tprintf(", %d more are in no file", job.outside) if job.outside > 0 else ""
	if count == 0 {
		editor.say(c.e, "No %s found%s", what, skipped)
		return
	}
	if _show_list(c.e, LIST_TITLES[job.asked.kind], &job.list) do editor.say(c.e, "%d %s%s", count, what, skipped)
}

// _location reads a Location, a LocationLink, or the location of a symbol,
// which may say no more than the file. path is "" for what is in no file.
@(private)
_location :: proc(v: json.Value) -> (path: string, place: Position) {
	obj, _ := v.(json.Object)
	uri, _ := obj["uri"].(json.String)
	range := obj["range"]
	if target, is_link := obj["targetUri"].(json.String); is_link {
		uri = target
		range = obj["targetSelectionRange"]
		if range == nil do range = obj["targetRange"]
	}
	place, _, _ = _parse_range(range)
	return _uri_to_path(uri), place
}

@(private)
_list_references :: proc(job: ^List_Job, items: json.Array) {
	found := make([dynamic]Place, 0, len(items), context.temp_allocator)
	for item in items {
		path, place := _location(item)
		if path == "" {
			job.outside += 1
			continue
		}
		append(&found, Place{path = path, at = place, encoding = job.encoding})
	}
	_each_file(found[:], job.open[:], &job.list, _list_lines)
}

// _find_columns fills in the columns of places.
@(private)
_find_columns :: proc(places: []Place, open: []Open_Text) {
	_each_file(places, open, nil, proc(_: rawptr, text: ^rope.Node, places: []^Place) {
		for place in places do place.column = _column_in(text, place^)
	})
}

@(private)
_column_in :: proc(text: ^rope.Node, place: Place) -> Maybe(int) {
	if text == nil || place.at.line > layout.last_line(text) do return nil
	return _offset(text, place.at.line, place.at.column, place.encoding) - rope.line_start(text, place.at.line)
}

// Visit gets places that are all in one file, in the order of its text. text
// is nil when it cannot be read.
@(private)
Visit :: proc(data: rawptr, text: ^rope.Node, places: []^Place)

// _each_file visits the files of places, each once. Those that are not open
// are read, so it may take long.
@(private)
_each_file :: proc(places: []Place, open: []Open_Text, data: rawptr, visit: Visit) {
	sorted := make([]^Place, len(places), context.temp_allocator)
	for &place, i in places do sorted[i] = &place
	slice.stable_sort_by(sorted, proc(a, b: ^Place) -> bool {
		return a.path < b.path || a.path == b.path && _before(a.at, b.at)
	})
	for from := 0; from < len(sorted); {
		to := from + 1
		for to < len(sorted) && sorted[to].path == sorted[from].path do to += 1
		_visit_file(sorted[from:to], open, data, visit)
		from = to
	}
}

@(private)
_visit_file :: proc(places: []^Place, open: []Open_Text, data: rawptr, visit: Visit) {
	pool: rope.Pool
	rope.pool_init(&pool)
	defer rope.pool_destroy(&pool)
	text: ^rope.Node
	is_open := false
	for entry in open do if entry.path == places[0].path {
		text, is_open = entry.text, true
	}
	if !is_open {
		// Only a file may be read: anything else could keep us waiting.
		info: posix.stat_t
		found := posix.stat(disk.c_path(places[0].path), &info) == .OK
		if found && posix.S_ISREG(info.st_mode) && info.st_size <= MAX_QUOTED_FILE {
			bytes, err := os.read_entire_file(places[0].path, context.allocator)
			if err == nil do text = rope.from_bytes(&pool, bytes)
			delete(bytes)
		}
	}
	defer if !is_open do rope.release(&pool, text)
	visit(data, text, places)
}

// _list_lines is a Visit that adds each line of places once to a List, with
// its text.
@(private)
_list_lines :: proc(data: rawptr, text: ^rope.Node, places: []^Place) {
	for place, i in places {
		if i > 0 && places[i - 1].at.line == place.at.line do continue
		buf: [MAX_LINE_SHOWN]u8 = ---
		line := ""
		if place.at.line <= layout.last_line(text) {
			start := rope.line_start(text, place.at.line)
			line = string(rope.read(text, start, buf[:min(len(buf), rope.line_end(text, place.at.line) - start)]))
			for len(line) == len(buf) { // do not cut a character
				_, size := utf8.decode_last_rune(line)
				line = line[:len(line) - size]
			}
		}
		place.column = _column_in(text, place^)
		_add_place((^List)(data), place^, strings.trim_space(line))
	}
}

// MAX_LINE_SHOWN is how much of a line a list quotes, in bytes.
@(private)
MAX_LINE_SHOWN :: 400

// MAX_QUOTED_FILE is the size up to which a file is read to quote from it.
@(private)
MAX_QUOTED_FILE :: 64 * 1024 * 1024

// _list_symbols adds DocumentSymbols with their children, SymbolInformation
// or WorkspaceSymbols.
@(private)
_list_symbols :: proc(job: ^List_Job, items: json.Array, depth: int) {
	INDENT :: "  "
	for item in items {
		symbol, _ := item.(json.Object)
		name, _ := symbol["name"].(json.String)
		if name == "" do continue
		path, about := job.own, ""
		place: Position
		if location, located := symbol["location"]; located {
			path, place = _location(location)
			if within, _ := symbol["containerName"].(json.String); within != "" do about = fmt.tprintf(" (%s)", within)
		} else {
			known: bool
			if place, _, known = _parse_range(symbol["selectionRange"]); !known do place, _, _ = _parse_range(symbol["range"])
			if detail, _ := symbol["detail"].(json.String); detail != "" do about = fmt.tprintf(" %s", detail)
		}
		if path == "" {
			job.outside += 1
		} else {
			indent := strings.repeat(INDENT, depth, context.temp_allocator)
			_add_place(&job.list, {path = path, at = place, encoding = job.encoding}, fmt.tprintf("%s%s %s", indent, _symbol_kind(symbol["kind"]), _one_line(fmt.tprintf("%s%s", name, about))))
		}
		children, _ := symbol["children"].(json.Array)
		_list_symbols(job, children, depth + 1)
	}
}

@(private)
SYMBOL_KINDS := [?]string {
	"symbol", "file", "module", "namespace", "package", "class", "method", "property", "field", "constructor",
	"enum", "interface", "function", "variable", "constant", "string", "number", "boolean", "array", "object",
	"key", "null", "enum member", "struct", "event", "operator", "type parameter",
}

@(private)
_symbol_kind :: proc(v: json.Value) -> string {
	kind := _json_int(v)
	return SYMBOL_KINDS[kind] if kind > 0 && kind < len(SYMBOL_KINDS) else SYMBOL_KINDS[0]
}

@(private)
_cmd_definition :: proc(_: ^editor.Editor, data: rawptr, _: string, _: bool) {
	_ask_at_cursor((^Client)(data), .Definition)
}

// _ask_at_cursor asks what needs to know no more than the place.
@(private)
_ask_at_cursor :: proc(c: ^Client, kind: Kind, auto := false) {
	s, f := _asked_about(c, kind, quiet = auto)
	if s != nil do _ask_here(s, kind, fmt.tprintf("{{%s}}", _here_json(f)), auto = auto)
}

// Landing is where the cursor goes once the file of a definition is open.
@(private)
Landing :: struct {
	path:     string, // owned; "": nowhere
	place:    Position,
	encoding: Encoding,
}

@(private)
_show_definition :: proc(s: ^Server, asked: Pending, result: json.Value) {
	c := s.client
	if !_wanted(c, asked) do return
	target := result
	if several, is_list := result.(json.Array); is_list do target = several[0] if len(several) > 0 else nil
	path, place := _location(target)
	if path == "" {
		editor.say(c.e, "No definition found")
		return
	}
	delete(c.landing.path)
	c.landing = {strings.clone(path), place, s.encoding}
	editor.open_at(c.e, path, place.line)
	if !c.e.hold.active do _land(c, c.e.current) // it was open already
}

// _land puts the cursor on the column of the definition asked for, if d is
// where it is.
@(private)
_land :: proc(c: ^Client, d: ^editor.Document) {
	to := c.landing
	if to.path == "" do return
	c.landing = {}
	if d == c.e.current && d.path == to.path && rope.line_of(d.text, d.view.cursor) == to.place.line {
		editor.move(d, _offset(d.text, to.place.line, to.place.column, to.encoding))
	}
	delete(to.path)
}

@(private)
_show_hover :: proc(s: ^Server, asked: Pending, result: json.Value) {
	c := s.client
	if !_wanted(c, asked) do return
	obj, _ := result.(json.Object)
	text := _marked_text(obj["contents"])
	switch {
	case text == "":
		editor.say(c.e, "No hover info")
	case strings.contains_rune(text, '\n'):
		editor.new_scratch(c.e, "[hover]", {}, nil, transmute([]u8)text)
	case:
		editor.say(c.e, "%s", text)
	}
}

@(private)
_cmd_hover :: proc(_: ^editor.Editor, data: rawptr, _: string, _: bool) {
	_ask_at_cursor((^Client)(data), .Hover)
}

// _marked_text reads MarkupContent, a MarkedString, or the first of several.
@(private)
_marked_text :: proc(v: json.Value) -> string {
	#partial switch x in v {
	case json.String:
		return strings.trim_space(x)
	case json.Object:
		value, _ := x["value"].(json.String)
		return strings.trim_space(value)
	case json.Array:
		if len(x) > 0 do return _marked_text(x[0])
	}
	return ""
}
