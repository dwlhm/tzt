package editor

// Themes and versioned layers of span styling and line notes for documents.

import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import "tzt:buffer"
import "tzt:glyph"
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
	sign_add:        screen.Style,
	sign_change:     screen.Style,
	sign_delete:     screen.Style,
	cursor:          screen.Style, // where typing goes, too, beside the terminal's cursor
	gutter_current:  screen.Style, // the line with the cursor
	status_strong:   screen.Style, // parts of the status line that stand out from it
	status_notice:   screen.Style,
	status_place:    screen.Style,
	mode_command:    screen.Style,
	mode_insert:     screen.Style,
	mode_visual:     screen.Style,
	popup:           screen.Style,
	popup_selected:  screen.Style,
	heading:         screen.Style, // these are for text with a form, like Markdown
	strong:          screen.Style,
	code:            screen.Style,
	link:            screen.Style,
	faint:           screen.Style, // what is there but seldom read
	rule:            screen.Style, // lines and boxes around text
	mine:            screen.Style, // what the person says, in a conversation
	theirs:          screen.Style, // and who answers
	good:            screen.Style,
	warn:            screen.Style,
	bad:             screen.Style,
}

// indexed is the colour with this index in the terminal's palette of 256.
@(private)
_indexed :: proc(index: int) -> Color {
	return Color(index + 1)
}

// Each hue means one thing: blue where the person is, green what is good or
// new, yellow what wants attention, red what is wrong or gone. The backgrounds
// come with a text colour, so they also work on a light terminal.
default_theme :: proc() -> Theme {
	BLACK, TEXT, FAINT, LINE, BAR, RAISED :: 16, 252, 243, 240, 236, 239
	BLUE, GREEN, YELLOW, RED, PURPLE, ORANGE, CYAN :: 75, 114, 221, 203, 176, 209, 80
	return {
		gutter          = {fg = _indexed(LINE)},
		status          = {fg = _indexed(TEXT), bg = _indexed(BAR)},
		status_inactive = {fg = _indexed(FAINT), bg = _indexed(BAR)},
		error           = {fg = _indexed(RED), attrs = {.Bold}},
		selection       = {fg = _indexed(255), bg = _indexed(24)},
		border          = {fg = _indexed(LINE)},
		match           = {fg = _indexed(BLACK), bg = _indexed(YELLOW), attrs = {.Bold}},
		keyword         = {fg = _indexed(PURPLE), attrs = {.Bold}},
		string_lit      = {fg = _indexed(GREEN)},
		comment         = {fg = _indexed(245), attrs = {.Italic}},
		number          = {fg = _indexed(ORANGE)},
		type_name       = {fg = _indexed(CYAN)},
		function        = {fg = _indexed(BLUE)},
		diag_error      = {fg = _indexed(RED), attrs = {.Bold, .Underline}},
		diag_warn       = {fg = _indexed(YELLOW), attrs = {.Underline}},
		sign_add        = {fg = _indexed(GREEN)},
		sign_change     = {fg = _indexed(YELLOW)},
		sign_delete     = {fg = _indexed(RED)},
		cursor          = {fg = _indexed(BLACK), bg = _indexed(216)},
		gutter_current  = {fg = _indexed(BLUE), attrs = {.Bold}},
		status_strong   = {fg = _indexed(255), bg = _indexed(RAISED)},
		status_notice   = {fg = _indexed(YELLOW), bg = _indexed(BAR)},
		status_place    = {fg = _indexed(PURPLE), bg = _indexed(BAR)},
		mode_command    = {fg = _indexed(BLACK), bg = _indexed(BLUE), attrs = {.Bold}},
		mode_insert     = {fg = _indexed(BLACK), bg = _indexed(GREEN), attrs = {.Bold}},
		mode_visual     = {fg = _indexed(BLACK), bg = _indexed(YELLOW), attrs = {.Bold}},
		popup           = {fg = _indexed(TEXT), bg = _indexed(237)},
		popup_selected  = {fg = _indexed(255), bg = _indexed(24), attrs = {.Bold}},
		heading         = {fg = _indexed(222), attrs = {.Bold}},
		strong          = {attrs = {.Bold}},
		code            = {fg = _indexed(216), bg = _indexed(BAR)},
		link            = {fg = _indexed(CYAN), attrs = {.Underline}},
		faint           = {fg = _indexed(245)},
		rule            = {fg = _indexed(LINE)},
		mine            = {fg = _indexed(BLUE), attrs = {.Bold}},
		theirs          = {fg = _indexed(PURPLE), attrs = {.Bold}},
		good            = {fg = _indexed(GREEN), attrs = {.Bold}},
		warn            = {fg = _indexed(YELLOW)},
		bad             = {fg = _indexed(RED), attrs = {.Bold}},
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
	{"sign_add", offset_of(Theme, sign_add)},
	{"sign_change", offset_of(Theme, sign_change)},
	{"sign_delete", offset_of(Theme, sign_delete)},
	{"cursor", offset_of(Theme, cursor)},
	{"gutter_current", offset_of(Theme, gutter_current)},
	{"status_strong", offset_of(Theme, status_strong)},
	{"status_notice", offset_of(Theme, status_notice)},
	{"status_place", offset_of(Theme, status_place)},
	{"mode_command", offset_of(Theme, mode_command)},
	{"mode_insert", offset_of(Theme, mode_insert)},
	{"mode_visual", offset_of(Theme, mode_visual)},
	{"popup", offset_of(Theme, popup)},
	{"popup_selected", offset_of(Theme, popup_selected)},
	{"heading", offset_of(Theme, heading)},
	{"strong", offset_of(Theme, strong)},
	{"code", offset_of(Theme, code)},
	{"link", offset_of(Theme, link)},
	{"faint", offset_of(Theme, faint)},
	{"rule", offset_of(Theme, rule)},
	{"mine", offset_of(Theme, mine)},
	{"theirs", offset_of(Theme, theirs)},
	{"good", offset_of(Theme, good)},
	{"warn", offset_of(Theme, warn)},
	{"bad", offset_of(Theme, bad)},
}

theme_role :: proc(t: ^Theme, role: string) -> (^screen.Style, bool) {
	for entry in ROLE_OFFSETS {
		if entry.name == role do return (^screen.Style)(uintptr(t) + entry.offset), true
	}
	return nil, false
}

MAX_SPAN_LAYERS :: 16

// Span gives the bytes [start, end) a style. An empty one at the end of a line
// is one blank there, if its style has a background.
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

// Sign marks a line in a column of its own, left of the gutter. The column is
// there only while the document has signs.
Sign :: struct {
	line:  int,
	char:  rune, // one column wide
	style: screen.Style,
}

Sign_Layer :: struct {
	name:  string,
	signs: [dynamic]Sign,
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

// change_spans is set_spans after an edit that made [from, old_to) of the text
// that layer is for into [from, new_to). It is given the spans of that part; those
// before it stay, and those behind it move along. All must be in order.
change_spans :: proc(d: ^Document, layer: string, version: u64, from, old_to, new_to: int, spans: []Span) -> bool {
	if d == nil || version != d.version do return false
	for &existing in d.layers {
		if existing.name != layer do continue
		by_start :: proc(span: Span, at: int) -> slice.Ordering {
			return .Less if span.start < at else .Greater
		}
		first, _ := slice.binary_search_by(existing.spans[:], from, by_start)
		old_end, _ := slice.binary_search_by(existing.spans[:], old_to, by_start)
		_make_room(&existing.spans, first, old_end, len(spans))
		copy(existing.spans[first:], spans)
		if new_to != old_to do for &span in existing.spans[first + len(spans):] {
			span.start += new_to - old_to
			span.end += new_to - old_to
		}
		existing.version = version
		return true
	}
	return false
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

// set_signs replaces layer's signs on d if version matches d.version. signs
// must be sorted by line, at most one for each. Unlike spans they stay after an
// edit and move with their lines, so the column does not flicker while new ones
// are worked out. Where layers meet, the one added last is shown.
set_signs :: proc(d: ^Document, layer: string, version: u64, signs: []Sign) -> bool {
	if d == nil || version != d.version do return false
	buf: [glyph.SHAPE_BUFFER]u8
	for sign, i in signs {
		assert(i == 0 || signs[i - 1].line < sign.line, "editor: signs are not sorted by line")
		bytes, size := utf8.encode_rune(sign.char)
		shape := glyph.shape(bytes[:size], 0, &buf)
		assert(shape.cells == 1 && !shape.escaped, "editor: a sign is not one column wide")
	}
	_align(d)
	i := _sign_layer(d, layer)
	if i < 0 {
		i = len(d.signs)
		append(&d.signs, Sign_Layer{name = strings.clone(layer)})
	}
	clear(&d.signs[i].signs)
	append(&d.signs[i].signs, ..signs)
	return true
}

// clear_signs removes layer from d and frees its storage.
clear_signs :: proc(d: ^Document, layer: string) {
	if d == nil do return
	i := _sign_layer(d, layer)
	if i < 0 do return
	delete(d.signs[i].name)
	delete(d.signs[i].signs)
	ordered_remove(&d.signs, i)
}

// sign_at returns the sign shown on line.
sign_at :: proc(d: ^Document, line: int) -> (sign: Sign, ok: bool) {
	_align(d)
	#reverse for layer in d.signs {
		i, found := slice.binary_search_by(layer.signs[:], line, _sign_order)
		if found do return layer.signs[i], true
	}
	return
}

@(private)
_sign_order :: proc(sign: Sign, line: int) -> slice.Ordering {
	return slice.cmp(sign.line, line)
}

@(private)
_has_signs :: proc(d: ^Document) -> bool {
	for layer in d.signs do if len(layer.signs) > 0 do return true
	return false
}

@(private)
_align_signs :: proc(d: ^Document, change: buffer.Change) {
	if change.old_end == change.new_end do return
	for &layer in d.signs {
		first, _ := slice.binary_search_by(layer.signs[:], min(change.old_end, change.new_end), _sign_order)
		kept := first
		for sign in layer.signs[first:] {
			if sign.line < change.old_end do continue // its line is gone
			layer.signs[kept] = sign
			layer.signs[kept].line += change.new_end - change.old_end
			kept += 1
		}
		resize(&layer.signs, kept)
	}
}

@(private)
_sign_layer :: proc(d: ^Document, name: string) -> int {
	for layer, i in d.signs do if layer.name == name do return i
	return -1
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
