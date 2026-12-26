package editor

// Themes and versioned layers of span styling and line notes for documents.

import "core:slice"
import "core:strings"
import "tzt:screen"

Style :: screen.Style
Color :: screen.Color
Attribute :: screen.Attribute

Theme :: struct {
	gutter:          screen.Style,
	status:          screen.Style,
	status_inactive: screen.Style,
	error:           screen.Style,
	selection:       screen.Style,
	border:          screen.Style,
	match:           screen.Style,
	keyword:         screen.Style,
	string_lit:      screen.Style,
	comment:         screen.Style,
	number:          screen.Style,
	type_name:       screen.Style,
	function:        screen.Style,
	diag_error:      screen.Style,
	diag_warn:       screen.Style,
}

default_theme :: proc() -> Theme {
	return {
		gutter          = {attrs = {.Dim}},
		status          = {attrs = {.Reverse}},
		status_inactive = {attrs = {.Dim, .Reverse}},
		error           = {fg = 2, attrs = {.Bold}},
		selection       = {attrs = {.Reverse}},
		border          = {attrs = {.Dim}},
		match           = {fg = 1, bg = 222, attrs = {.Bold}},
		keyword         = {fg = 6, attrs = {.Bold}},
		string_lit      = {fg = 3},
		comment         = {fg = 245, attrs = {.Italic}},
		number          = {fg = 209},
		type_name       = {fg = 4},
		function        = {fg = 5},
		diag_error      = {fg = 2, attrs = {.Bold, .Underline}},
		diag_warn       = {fg = 4, attrs = {.Underline}},
	}
}

@(private)
ROLE_OFFSETS := [?]struct {
	name:   string,
	offset: uintptr,
} {
	{"gutter", offset_of(Theme, gutter)},
	{"status", offset_of(Theme, status)},
	{"status_inactive", offset_of(Theme, status_inactive)},
	{"error", offset_of(Theme, error)},
	{"selection", offset_of(Theme, selection)},
	{"border", offset_of(Theme, border)},
	{"match", offset_of(Theme, match)},
	{"keyword", offset_of(Theme, keyword)},
	{"string_lit", offset_of(Theme, string_lit)},
	{"comment", offset_of(Theme, comment)},
	{"number", offset_of(Theme, number)},
	{"type_name", offset_of(Theme, type_name)},
	{"function", offset_of(Theme, function)},
	{"diag_error", offset_of(Theme, diag_error)},
	{"diag_warn", offset_of(Theme, diag_warn)},
}

theme_role :: proc(t: ^Theme, role: string) -> (^screen.Style, bool) {
	for entry in ROLE_OFFSETS {
		if entry.name == role do return (^screen.Style)(uintptr(t) + entry.offset), true
	}
	return nil, false
}

MAX_SPAN_LAYERS :: 16

Span :: struct {
	start, end: int,
	style:      screen.Style,
}

Span_Layer :: struct {
	name:    string,
	version: u64,
	spans:   [dynamic]Span,
}

Line_Note :: struct {
	line:  int,
	text:  string,
	style: screen.Style,
}

Note_Layer :: struct {
	name:    string,
	version: u64,
	notes:   [dynamic]Line_Note,
}

// set_spans replaces layer's spans on d if version matches d.version.
set_spans :: proc(d: ^Document, layer: string, version: u64, spans: []Span) -> bool {
	if d == nil || version != d.version do return false
	for &existing in d.layers {
		if existing.name != layer do continue
		existing.version = version
		clear(&existing.spans)
		append(&existing.spans, ..spans)
		return true
	}
	created := Span_Layer{name = strings.clone(layer), version = version}
	append(&created.spans, ..spans)
	append(&d.layers, created)
	return true
}

// clear_spans removes layer from d and frees its storage.
clear_spans :: proc(d: ^Document, layer: string) {
	if d == nil do return
	for &existing, i in d.layers {
		if existing.name != layer do continue
		delete(existing.name)
		delete(existing.spans)
		ordered_remove(&d.layers, i)
		return
	}
}

// set_notes replaces layer's notes on d if version matches d.version. notes
// must be sorted by line; their text is copied. Of several notes on one line
// only the first is shown.
set_notes :: proc(d: ^Document, layer: string, version: u64, notes: []Line_Note) -> bool {
	if d == nil || version != d.version do return false
	sorted := slice.is_sorted_by(notes, proc(a, b: Line_Note) -> bool { return a.line < b.line })
	assert(sorted, "editor: notes are not sorted by line")
	i := _note_layer(d, layer)
	if i < 0 {
		i = len(d.notes)
		append(&d.notes, Note_Layer{name = strings.clone(layer)})
	}
	target := &d.notes[i]
	target.version = version
	_drop_notes(target)
	for note in notes do append(&target.notes, Line_Note{note.line, strings.clone(note.text), note.style})
	return true
}

// clear_notes removes layer from d and frees its storage.
clear_notes :: proc(d: ^Document, layer: string) {
	if d == nil do return
	i := _note_layer(d, layer)
	if i < 0 do return
	_free_note_layer(&d.notes[i])
	ordered_remove(&d.notes, i)
}

// _note_layer returns the index of the layer called name, -1 if there is none.
@(private)
_note_layer :: proc(d: ^Document, name: string) -> int {
	for layer, i in d.notes do if layer.name == name do return i
	return -1
}

@(private)
_drop_notes :: proc(layer: ^Note_Layer) {
	for note in layer.notes do delete(note.text)
	clear(&layer.notes)
}

@(private)
_free_note_layer :: proc(layer: ^Note_Layer) {
	_drop_notes(layer)
	delete(layer.notes)
	delete(layer.name)
}
