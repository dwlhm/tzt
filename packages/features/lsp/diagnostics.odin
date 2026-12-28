package lsp

// Errors and warnings: shown in the text, gone through one by one, or listed
// for all files.

import "core:encoding/json"
import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"
import "tzt:editor"
import "tzt:glyph"
import "tzt:layout"
import "tzt:rope"

// The span and note layers diagnostics are shown in.
@(private)
DIAGNOSTICS_LAYER :: "diagnostics"

// MAX_SHOWN is how many diagnostics of one file are shown in its text, errors
// before anything else. The list and the jumps know all of them.
@(private)
MAX_SHOWN :: 256

@(private)
Severity :: enum {
	Error = 1,
	Warning,
	Info,
	Hint,
}

@(private)
Diagnostic :: struct {
	first, last: Position,
	severity:    Severity,
	message:     string,
}

// Report is all a server says about one file.
@(private)
Report :: struct {
	version: int, // of the text it is about; 0: unknown
	items:   []Diagnostic, // in the order of the text
}

@(private)
_free_diagnostics :: proc(items: []Diagnostic) {
	for item in items do delete(item.message)
	delete(items)
}

@(private)
_parse_report :: proc(v: json.Value) -> (path: string, report: Report) {
	params, _ := v.(json.Object)
	uri, _ := params["uri"].(json.String)
	list, is_list := params["diagnostics"].(json.Array)
	if !is_list do return
	path = _uri_to_path(uri, context.allocator)
	if path == "" do return
	report.version = _json_int(params["version"])
	items := make([dynamic]Diagnostic, 0, len(list))
	for entry in list {
		obj, _ := entry.(json.Object)
		first, last, ok := _parse_range(obj["range"])
		if !ok do continue
		message, _ := obj["message"].(json.String)
		severity := Severity(_json_int(obj["severity"]))
		if severity < min(Severity) || severity > max(Severity) do severity = .Error
		append(&items, Diagnostic{first, last, severity, strings.clone(message)})
	}
	slice.stable_sort_by(items[:], proc(a, b: Diagnostic) -> bool {return _before(a.first, b.first)})
	shrink(&items)
	report.items = items[:]
	return
}

@(private)
_before :: proc(a, b: Position) -> bool {
	return a.line < b.line || a.line == b.line && a.column < b.column
}

// _store_report takes over path and report.
@(private)
_store_report :: proc(s: ^Server, path: string, report: Report) {
	file: ^File
	for _, f in s.client.files do if f.server == s && f.path == path do file = f
	if file != nil && file.open && report.version != 0 && report.version < file.version {
		delete(path)
		_free_diagnostics(report.items)
		return // the text has changed since; there will be another one
	}
	if path in s.diagnostics {
		key, old := delete_key(&s.diagnostics, path)
		delete(key)
		_free_diagnostics(old.items)
	}
	if len(report.items) > 0 {
		s.diagnostics[path] = report
	} else {
		delete(path)
		_free_diagnostics(report.items)
	}
	if file != nil do _apply_diagnostics(file)
}

@(private)
_apply_diagnostics :: proc(f: ^File) {
	s, d := f.server, f.document
	items := s.diagnostics[f.path].items
	if len(items) == 0 {
		_clear_diagnostics(d)
		return
	}
	theme := &s.client.e.theme
	last_line := layout.last_line(d.text)
	spans := make([dynamic]editor.Span, 0, min(len(items), MAX_SHOWN), context.temp_allocator)
	notes := make([dynamic]editor.Line_Note, 0, min(len(items), MAX_SHOWN), context.temp_allocator)
	shown := 0
	for severity in Severity do for item in items {
		if item.severity != severity do continue
		if shown == MAX_SHOWN do break
		shown += 1
		style := theme.diag_error if severity == .Error else theme.diag_warn
		if message := _first_line(item.message); message != "" {
			note_style := style
			note_style.attrs += {.Italic}
			append(&notes, editor.Line_Note{clamp(item.first.line, 0, last_line), message, note_style})
		}
		start := _offset(d.text, item.first.line, item.first.column, s.encoding)
		end := _offset(d.text, item.last.line, item.last.column, s.encoding)
		if end <= start do end = min(start + 1, rope.length(d.text))
		if start < end do append(&spans, editor.Span{start, end, style})
	}
	_publish_notes(d, notes[:])

	slice.stable_sort_by(spans[:], proc(a, b: editor.Span) -> bool { return a.start < b.start })
	kept, covered := 0, 0
	for span in spans {
		start := max(span.start, covered)
		if start >= span.end do continue
		spans[kept] = {start, span.end, span.style}
		kept += 1
		covered = span.end
	}
	editor.set_spans(d, DIAGNOSTICS_LAYER, d.version, spans[:kept])
}

// _publish_notes shows the first of notes on each line.
@(private)
_publish_notes :: proc(d: ^editor.Document, notes: []editor.Line_Note) {
	slice.stable_sort_by(notes, proc(a, b: editor.Line_Note) -> bool { return a.line < b.line })
	count := 0
	for note in notes {
		if count > 0 && notes[count - 1].line == note.line do continue
		notes[count] = {note.line, fmt.tprintf("● %s", note.text), note.style}
		count += 1
	}
	editor.set_notes(d, DIAGNOSTICS_LAYER, d.version, notes[:count])
}

@(private)
_clear_diagnostics :: proc(d: ^editor.Document) {
	editor.clear_spans(d, DIAGNOSTICS_LAYER)
	editor.clear_notes(d, DIAGNOSTICS_LAYER)
}

@(private)
_cmd_next_diagnostic :: proc(_: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	_go_to_diagnostic((^Client)(data), arguments, 1)
}

@(private)
_cmd_previous_diagnostic :: proc(_: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	_go_to_diagnostic((^Client)(data), arguments, -1)
}

// _go_to_diagnostic moves the cursor over count places with diagnostics, or to
// the last one that way, and shows what is said there.
@(private)
_go_to_diagnostic :: proc(c: ^Client, arguments: string, step: int) {
	e, d := c.e, c.e.current
	count := 1
	if text := strings.trim_space(arguments); text != "" {
		ok: bool
		if count, ok = strconv.parse_int(text, 10); !ok || count < 1 {
			editor.fail(e, "Not a count: %s", text)
			return
		}
	}
	f := c.files[d]
	items: []Diagnostic
	if f != nil && f.server != nil do items = f.server.diagnostics[f.path].items
	if len(items) == 0 {
		editor.say(e, "No diagnostics in this file")
		return
	}
	found := -1
	at := d.view.cursor
	line, last_line := rope.line_of(d.text, at), layout.last_line(d.text)
	for i := 0 if step > 0 else len(items) - 1; i >= 0 && i < len(items); i += step {
		// Most are ruled out by their line, without a look at the text.
		own := min(items[i].first.line, last_line)
		if step > 0 && own < line || step < 0 && own > line do continue
		place := _landing_place(f, items[i])
		if step > 0 && place <= at || step < 0 && place >= at do continue
		found, at, line = i, place, own
		count -= 1
		if count == 0 do break
	}
	if found < 0 {
		editor.say(e, "No diagnostic below" if step > 0 else "No diagnostic above")
		return
	}
	editor.move(d, at)
	first, others := found, -1
	for item, i in items {
		if item.first.line < items[found].first.line - 1 do continue
		if item.first.line > items[found].first.line + 1 do break
		if _landing_place(f, item) != at do continue
		others += 1
		if item.severity < items[first].severity || item.severity == items[first].severity && i < first do first = i
	}
	item := items[first]
	more := fmt.tprintf(" (and %d more here)", others) if others > 0 else ""
	editor.say(e, "%s: %s%s", SEVERITY_NAMES[item.severity], _one_line(item.message), more)
}

@(private)
SEVERITY_NAMES := [Severity]string {
	.Error   = "error",
	.Warning = "warning",
	.Info    = "info",
	.Hint    = "hint",
}

// _landing_place returns where the cursor ends up on item: at the end of a
// line it stays on the last character.
@(private)
_landing_place :: proc(f: ^File, item: Diagnostic) -> int {
	text := f.document.text
	at := _offset(text, item.first.line, item.first.column, f.server.encoding)
	line := rope.line_of(text, at)
	if at == rope.line_end(text, line) && at > rope.line_start(text, line) do return glyph.prev(text, at)
	return at
}

@(private)
SEVERITY_TAGS := [Severity]string {
	.Error   = "ERROR",
	.Warning = "WARN",
	.Info    = "INFO",
	.Hint    = "HINT",
}

@(private)
_cmd_diagnostics :: proc(e: ^editor.Editor, data: rawptr, _: string, _: bool) {
	c := (^Client)(data)
	Row :: struct {
		path:     string,
		item:     ^Diagnostic,
		encoding: Encoding,
	}
	rows := make([dynamic]Row, context.temp_allocator)
	for s in c.servers {
		for path, report in s.diagnostics do for &item in report.items do append(&rows, Row{path, &item, s.encoding})
	}
	if len(rows) == 0 {
		editor.say(e, "No diagnostics")
		return
	}
	slice.stable_sort_by(rows[:], proc(a, b: Row) -> bool {
		if a.item.severity != b.item.severity do return a.item.severity < b.item.severity
		if a.path != b.path do return a.path < b.path
		return _before(a.item.first, b.item.first)
	})
	errors := 0
	list := _make_list(c.cwd)
	for row in rows {
		if row.item.severity == .Error do errors += 1
		place := Place{path = row.path, at = row.item.first, encoding = row.encoding}
		_add_place(&list, place, fmt.tprintf("[%s] %s", SEVERITY_TAGS[row.item.severity], _one_line(row.item.message)))
	}

	open := _open_texts(c)
	all_open := true
	check: for place in list.places {
		for entry in open do if entry.path == place.path do continue check
		all_open = false
		break
	}
	if all_open do _find_columns(list.places[:], open[:])
	shown := _show_list(e, "[diagnostics]", &list)
	if shown do editor.say(e, "%d diagnostics, %d errors", len(rows), errors)
	if shown && !all_open {
		_find_columns_later(c, open)
	} else {
		_free_open_texts(e, &open)
	}
}

// Column_Job finds the columns of a list that is shown already, in files that
// must be read for that.
@(private)
Column_Job :: struct {
	using work: Work,
	e:         ^editor.Editor,
	list:      u64, // id of its document
	places:    [dynamic]Place, // copies: the list may be closed meanwhile
	open:      [dynamic]Open_Text,
	ticket:    u64,
	cancelled: bool,
}

// _find_columns_later is for the list in view, and takes over open. Keys wait
// for it, so that Enter goes to the right place however fast it comes.
@(private)
_find_columns_later :: proc(c: ^Client, open: [dynamic]Open_Text) {
	job := new(Column_Job)
	job.e, job.list, job.open = c.e, c.e.current.id, open
	for place in (^List_State)(c.e.current.source_state).places {
		copied := place
		copied.path = strings.clone(place.path)
		append(&job.places, copied)
	}
	job.ticket = editor.hold(c.e, &job.cancelled)
	_start_work(c, &job.work, job, proc(data: rawptr) {
		job := (^Column_Job)(data)
		_find_columns(job.places[:], job.open[:])
	}, _columns_found)
}

@(private)
_columns_found :: proc(data: rawptr) {
	job := (^Column_Job)(data)
	_end_work(&job.work)
	if editor.unhold(job.e, job.ticket) && job.e.current.id == job.list {
		list := (^List_State)(job.e.current.source_state)
		for place, i in job.places do list.places[i].column = place.column
	}
	_free_open_texts(job.e, &job.open)
	_free_places(&job.places)
	free(job)
}

// _line_diagnostics_json returns what the server said about line, the way it
// wants to hear it again.
@(private)
_line_diagnostics_json :: proc(f: ^File, line: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	for item in f.server.diagnostics[f.path].items {
		if item.first.line != line do continue
		if strings.builder_len(b) > 0 do strings.write_byte(&b, ',')
		fmt.sbprintf(
			&b,
			`{{"range":%s,"severity":%d,"message":"%s"}}`,
			_range_json(item.first, item.last), int(item.severity), _escape_json(item.message),
		)
	}
	return strings.to_string(b)
}

@(private)
_range_json :: proc(first, last: Position) -> string {
	return fmt.tprintf(
		`{{"start":{{"line":%d,"character":%d}},"end":{{"line":%d,"character":%d}}}}`,
		first.line, first.column, last.line, last.column,
	)
}
