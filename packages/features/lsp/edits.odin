package lsp

// Changes a server works out: formatting, code actions and renames.

import "core:encoding/json"
import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"
import "tzt:buffer"
import "tzt:editor"
import "tzt:rope"

@(private)
Text_Edit :: struct {
	first, last: Position,
	new_text:    string,
}

@(private)
Byte_Edit :: struct {
	start, end: int,
	text:       string,
}

@(private)
Action_Item :: struct {
	title: string,
	edit:  Workspace_Edit,
}

@(private)
Action_State :: struct {
	server: ^Server,
	asked:  Pending,
	items:  [dynamic]Action_Item,
}

@(private)
_cmd_format :: proc(_: ^editor.Editor, data: rawptr, _: string, _: bool) {
	_request_format((^Client)(data), false)
}

@(private)
_request_format :: proc(c: ^Client, then_save: bool) {
	s, f := _asked_about(c, .Format, quiet = then_save)
	if s == nil do return
	params := fmt.tprintf(`{{"textDocument":{{"uri":"%s"}},"options":{{"tabSize":4,"insertSpaces":false}}}}`, _path_to_uri(f.path))
	_ask_here(s, .Format, params, then_save = then_save)
}

@(private)
_handle_format :: proc(s: ^Server, asked: Pending, result: json.Value) {
	e, d := s.client.e, asked.document
	if d.version != asked.version {
		if !asked.then_save do editor.say(e, "Not formatted: the text has changed since")
		return
	}
	list, _ := result.(json.Array)
	edits := _parse_text_edits(list, context.temp_allocator)
	if !_apply_doc_edits(e, d, edits[:], s.encoding) {
		if !asked.then_save do editor.say(e, "Already formatted")
		return
	}
	editor.say(e, "Formatted (%d edits)", len(edits))
	if asked.then_save && d == e.current {
		s.client.skip_next_save = true
		editor.save(e)
	}
}

@(private)
_cmd_code_action :: proc(_: ^editor.Editor, data: rawptr, _: string, _: bool) {
	s, f := _asked_about((^Client)(data), .Code_Action)
	if s == nil do return
	d := f.document
	at: Position
	at.line, at.column = _position(d.text, d.view.cursor, s.encoding)
	_ask_here(s, .Code_Action, fmt.tprintf(
		`{{"textDocument":{{"uri":"%s"}},"range":%s,"context":{{"diagnostics":[%s]}}}}`,
		_path_to_uri(f.path), _range_json(at, at), _line_diagnostics_json(f, at.line),
	))
}

@(private)
_handle_code_actions :: proc(s: ^Server, asked: Pending, result: json.Value) {
	c := s.client
	if !_wanted(c, asked) do return
	list, _ := result.(json.Array)
	if len(list) == 0 {
		editor.say(c.e, "No code actions")
		return
	}
	items := make([dynamic]Action_Item)
	for entry in list {
		action, _ := entry.(json.Object)
		title, _ := action["title"].(json.String)
		if title == "" do continue
		edit := _parse_workspace_edit(action["edit"])
		if len(edit.files) == 0 && edit.problem == "" {
			_free_workspace_edit(&edit)
			continue
		}
		append(&items, Action_Item{strings.clone(_one_line(title)), edit})
	}
	switch len(items) {
	case 0:
		delete(items)
		editor.say(c.e, "No applicable code actions")
		return
	case 1:
		_carry_out_action(s, asked, items[0])
		_free_action_items(&items)
		return
	}
	state := new_clone(Action_State{s, asked, items})
	b := strings.builder_make(context.temp_allocator)
	for it, i in items {
		if i > 0 do strings.write_byte(&b, '\n')
		fmt.sbprintf(&b, "%d  %s", i + 1, it.title)
	}
	editor.new_scratch(c.e, "[actions]", {forget = _forget_actions, follow = _follow_actions, dismissable = true}, state, b.buf[:], draft = editor.READOUT)
}

@(private)
_forget_actions :: proc(state: rawptr) {
	if state == nil do return
	s := (^Action_State)(state)
	_free_action_items(&s.items)
	free(s)
}

@(private)
_free_action_items :: proc(items: ^[dynamic]Action_Item) {
	for &it in items {
		delete(it.title)
		_free_workspace_edit(&it.edit)
	}
	delete(items^)
}

@(private)
_follow_actions :: proc(state: rawptr, _: string, line: string, _: int) -> editor.Follow_Target {
	s := (^Action_State)(state)
	if s == nil || line == "" do return {}
	number, _, _ := strings.partition(line, " ")
	idx, ok := strconv.parse_int(number, 10)
	if !ok || idx < 1 || idx > len(s.items) do return {}
	e := s.server.client.e
	for d in e.documents do if d.id == s.asked.id && d.version == s.asked.version {
		editor.show(e, d)
		_carry_out_action(s.server, s.asked, s.items[idx - 1])
		return {document = d, line = -1}
	}
	editor.fail(e, "The text has changed since: ask for the actions again")
	return {}
}

@(private)
_carry_out_action :: proc(s: ^Server, asked: Pending, action: Action_Item) {
	_carry_out(s, asked, action.edit, "[fix]", fmt.tprintf("Applied: %s", action.title))
}

@(private)
_cmd_rename :: proc(_: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	c := (^Client)(data)
	new_name := strings.trim_space(arguments)
	if new_name == "" {
		editor.fail(c.e, "Usage: :lsp-rename <new-name>")
		return
	}
	s, f := _asked_about(c, .Rename)
	if s == nil do return
	_free_name(&c.renaming)
	c.renaming = {strings.clone(editor.word_at_cursor(f.document)), strings.clone(new_name)}
	_ask_here(s, .Rename, fmt.tprintf(`{{%s,"newName":"%s"}}`, _here_json(f), _escape_json(new_name)))
}

@(private)
_handle_rename :: proc(s: ^Server, asked: Pending, result: json.Value) {
	c := s.client
	if !_wanted(c, asked) do return
	edit := _parse_workspace_edit(result)
	defer _free_workspace_edit(&edit)
	if len(edit.files) == 0 && edit.problem == "" {
		editor.say(c.e, "Nothing to rename")
		return
	}
	_carry_out(s, asked, edit, "[rename]", "Renamed", c.renaming)
}

// _byte_edits says where in text edits are, in order. Of two that overlap the
// later one is left out. sound: they are all in the text, and only copies were
// left out.
@(private)
_byte_edits :: proc(text: ^rope.Node, edits: []Text_Edit, encoding: Encoding) -> (kept: []Byte_Edit, sound: bool) {
	// The start of the line after the last one is the end of the text. A column
	// past the end of its line means that end, says the protocol.
	place :: proc(text: ^rope.Node, p: Position, encoding: Encoding) -> (at: int, inside: bool) {
		lines := rope.line_count(text)
		inside = p.line < lines || p.line == lines && p.column == 0
		if start := rope.line_start(text, p.line); start == rope.length(text) do return start, inside
		return _offset(text, p.line, p.column, encoding), inside
	}
	sound = true
	out := make([]Byte_Edit, len(edits), context.temp_allocator)
	for edit, i in edits {
		start, start_inside := place(text, edit.first, encoding)
		end, end_inside := place(text, edit.last, encoding)
		if !start_inside || !end_inside || _before(edit.last, edit.first) do sound = false
		out[i] = {start, max(start, end), edit.new_text}
	}
	slice.stable_sort_by(out, proc(a, b: Byte_Edit) -> bool {
		return a.start < b.start || (a.start == b.start && a.end < b.end)
	})
	count, covered := 0, 0
	for edit in out {
		if edit.start < covered {
			if edit != out[count - 1] do sound = false
			continue
		}
		out[count] = edit
		count += 1
		covered = edit.end
	}
	return out[:count], sound
}

// _apply_doc_edits changes d, wherever it is shown, as one step to undo.
@(private)
_apply_doc_edits :: proc(e: ^editor.Editor, d: ^editor.Document, edits: []Text_Edit, encoding: Encoding) -> bool {
	if len(edits) == 0 do return false
	changes := make([dynamic]buffer.Edit, 0, len(edits), context.temp_allocator)
	defer for change in changes do rope.release(&e.pool, change.text)
	placed, _ := _byte_edits(d.text, edits, encoding)
	for edit in placed {
		append(&changes, buffer.Edit{edit.start, edit.end, rope.from_bytes(&e.pool, transmute([]u8)edit.text)})
	}
	editor.change_document(e, d, changes[:])
	return true
}

@(private)
_parse_text_edits :: proc(list: json.Array, allocator := context.allocator) -> [dynamic]Text_Edit {
	out := make([dynamic]Text_Edit, 0, len(list), allocator)
	for item in list {
		obj, _ := item.(json.Object)
		first, last, placed := _parse_range(obj["range"])
		new_text, has_text := obj["newText"].(json.String)
		if placed && has_text do append(&out, Text_Edit{first, last, strings.clone(new_text, allocator)})
	}
	return out
}
