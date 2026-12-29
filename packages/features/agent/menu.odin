package agent

// A menu is a document whose lines run a command on Enter: the settings of an
// agent, and the list of conversations.

import "core:strings"
import "tzt:buffer"
import "tzt:editor"
import "tzt:rope"

@(private)
Menu :: struct {
	talk:  u64, // the document of the conversation it is about, or 0
	from:  u64, // the file that was in view before it, or 0
	lines: [dynamic]Menu_Line,
}

@(private)
Menu_Line :: struct {
	text:      string,
	style:     editor.Style,
	command:   string, // "": Enter does nothing here; not owned
	arguments: string,
	talk:      u64, // the document of the conversation that ends without this line, or 0
	earlier:   bool, // the agent deletes the session in arguments without this line
	busy:      string, // why that should not happen unasked, or ""; not owned
	fixed:     string, // why the line cannot be deleted, or ""; not owned
}

// _add_line copies text and arguments. The line is valid until the next one.
@(private)
_add_line :: proc(menu: ^Menu, text: string, style := editor.Style{}, command := "", arguments := "") -> ^Menu_Line {
	append(&menu.lines, Menu_Line{text = strings.clone(text), style = style, command = command, arguments = strings.clone(arguments)})
	return &menu.lines[len(menu.lines) - 1]
}

@(private)
_forget_menu :: proc(state: rawptr) {
	menu := (^Menu)(state)
	for line in menu.lines {
		delete(line.text)
		delete(line.arguments)
	}
	delete(menu.lines)
	free(menu)
}

// _menu_of returns the menu that d shows, or nil.
@(private)
_menu_of :: proc(d: ^editor.Document) -> ^Menu {
	return (^Menu)(d.source_state) if d.source.forget == _forget_menu else nil
}

// _open_menu shows menu, which it owns from then on, with the cursor in the
// line at.
@(private)
_open_menu :: proc(e: ^editor.Editor, path: string, menu: ^Menu, at: int, save: proc(s: ^editor.Save) -> editor.Save_Status = nil) {
	source := editor.Source{follow = _follow_menu, forget = _forget_menu, save = save, dismissable = true}
	d := editor.new_scratch(e, path, source, menu, transmute([]u8)_menu_text(menu), draft = 0 if save != nil else editor.READOUT)
	if d == nil do return
	buffer.forget_steps(&d.buffer) // to the menu that was there before
	d.bare = true
	editor.move(d, rope.line_start(d.text, at))
	_color_menu(d, menu)
}

@(private)
_menu_text :: proc(menu: ^Menu) -> string {
	b := strings.builder_make(context.temp_allocator)
	for line in menu.lines {
		strings.write_string(&b, line.text)
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

// MENU_LAYER is where a menu has its colours.
@(private)
MENU_LAYER :: "agent-menu"

@(private)
_color_menu :: proc(d: ^editor.Document, menu: ^Menu) {
	spans := make([dynamic]editor.Span, context.temp_allocator)
	at := rope.line_numbered(d.text, 0)
	for line, i in menu.lines {
		if i > 0 do at = rope.line_after(d.text, at)
		if line.style != {} do append(&spans, editor.Span{at.start, at.end, line.style})
	}
	editor.set_spans(d, MENU_LAYER, d.version, spans[:])
}

// _renew_menu puts menu, which it owns from then on, in the place of the one
// that d shows and that nobody has edited. The cursor stays with its line.
@(private)
_renew_menu :: proc(e: ^editor.Editor, d: ^editor.Document, menu: ^Menu) {
	old := _menu_of(d)
	lines := _rows(d.text) // some of old may be deleted
	edits := make([dynamic]buffer.Edit, context.temp_allocator)
	defer for edit in edits do rope.release(&e.pool, edit.text)
	if len(lines) == len(menu.lines) {
		for line, i in menu.lines do if line.text != lines[i] {
			append(&edits, buffer.Edit{rope.line_start(d.text, i), rope.line_end(d.text, i), rope.from_bytes(&e.pool, transmute([]u8)line.text)})
		}
		if len(edits) > 0 do editor.change_document(e, d, edits[:])
	} else {
		here: Menu_Line
		at := min(rope.line_of(d.text, d.view.cursor), len(lines) - 1)
		if at >= 0 do for line in old.lines do if line.text == lines[at] do here = line
		append(&edits, buffer.Edit{0, rope.length(d.text), rope.from_bytes(&e.pool, transmute([]u8)_menu_text(menu))})
		editor.change_document(e, d, edits[:])
		for line, i in menu.lines do if here.command != "" && line.command == here.command && line.arguments == here.arguments {
			editor.move(d, rope.line_start(d.text, i))
			break
		}
	}
	buffer.forget_steps(&d.buffer) // u is for what the person deletes
	d.saved = d.state
	menu.talk, menu.from = old.talk, old.from
	_forget_menu(old)
	d.source_state = menu
	_color_menu(d, menu)
}

// _follow_menu goes by the text, as lines above may have been deleted. Two
// lines with the same text are told apart by where they are.
@(private)
_follow_menu :: proc(state: rawptr, _, text: string, number: int) -> editor.Follow_Target {
	menu := (^Menu)(state)
	nothing := editor.Follow_Target{line = -1}
	if text == "" do return nothing
	found := -1
	// text is only the start of a very long line.
	if number < len(menu.lines) && strings.has_prefix(menu.lines[number].text, text) {
		found = number
	} else do for line, i in menu.lines do if line.text == text {
		if found >= 0 do return nothing
		found = i
	}
	if found < 0 || menu.lines[found].command == "" do return nothing
	// The command may replace the menu.
	return {line = -1, command = menu.lines[found].command, arguments = strings.clone(menu.lines[found].arguments, context.temp_allocator)}
}
