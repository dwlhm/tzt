package vim

// Vim's grammar on the editor's public API: counts, operators, motions, text
// objects, visual selection, registers and the dot command.
//
//   vim.odin       the state, a key press from start to end, modes
//   grammar.odin   which keys there are, and what a sequence means
//   motion.odin    where a motion goes; text objects
//   scope.odin     functions, types, blocks and arguments
//   operator.odin  motions with counts, operators
//   command.odin   the other commands
//   visual.odin    selections
//   insert.odin    typing
//   snippet.odin   a snippet being filled in; snippet_text.odin: its grammar
//   follow.odin    places that are kept while the text changes
//   the rest      one file for each thing it is named after

import "tzt:buffer"
import "tzt:editor"
import "tzt:glyph"
import "tzt:keys"
import "tzt:layout"
import "tzt:rope"

@(private)
Mode :: enum {
	Normal,
	Insert,
	Visual,
	Visual_Line,
	Visual_Block,
}

@(private)
MODE_NAMES := [Mode]string {
	.Normal       = editor.NORMAL,
	.Insert       = editor.INSERT,
	.Visual       = editor.VISUAL,
	.Visual_Line  = editor.VISUAL_LINE,
	.Visual_Block = editor.VISUAL_BLOCK,
}

// END_COLUMN is the wanted column after $: the end of every line.
@(private)
END_COLUMN :: max(int) / 2

// WHEEL_ROWS is how far one notch of the mouse wheel scrolls.
@(private)
WHEEL_ROWS :: 3

// The span layers this feature draws with.
@(private)
BLOCK_LAYER :: "block"
@(private)
BRACKET_LAYER :: "bracket"

Vim :: struct {
	mode:          Mode,
	count:         int, // 0: none typed
	operator:      rune, // d c y > < !, or 0
	op_count:      int, // the count typed before the operator
	waiting:       Act, // what needs one more character
	sequence:      [editor.KEY_SEQUENCE_MAX]keys.Stroke, // the start of longer keys
	typed:         int, // how much of it
	anchor:        int, // where the visual selection began
	selecting:     u64, // the id of the document it is in
	block_insert:  Block_Insert,
	last_find:     Find,
	surround:      Surround,
	folds:         Folds,
	many:          Many,
	snippet:       Snippet,
	reg_name:      rune, // 0 unnamed, '+' clipboard, 'a'..'z' named, 'A'..'Z' append
	register:      ^rope.Node,
	linewise:      bool, // the register holds whole lines
	registers:     [26]Register,
	system:        Register, // what the clipboard of the system had when it was last asked
	asked:         Asked_Paste,
	drag:          Drag,
	only_now:      bool, // the keys of the command being typed would do something else later
	pool:         ^rope.Pool,

	recording:     [dynamic]Recorded, // the command being typed
	repeatable:    [dynamic]Recorded, // the last one that changed text
	pressing:      bool,
	pair:          Pair, // of the key being pressed
	done:          Done, // of that, too
	changed:       bool,
	repeating:     bool,

	marks:         [26]Position,
	jumps:         [dynamic]Position,
	jump_index:    int,

	macro_reg:     u8, // 'a'..'z' while recording, or 0
	macro_buf:     [dynamic]Recorded,
	macros:        [26][dynamic]Recorded,
	last_macro:    u8, // 'a'..'z' for @@, or 0
	macro_depth:   int,
	macro_aborted: bool,
	filtered:      Range, // what the prompt of ! is about
	sel_stack:     [dynamic][2]int, // good for the text in seen only
	seen:          Seen,
}

add :: proc(e: ^editor.Editor) -> ^Vim {
	v := new(Vim)
	v.pool = &e.pool
	e.keyboard = {press, _settle, v}
	editor.add_command(e, "snippet-insert", {run = _cmd_snippet_insert, data = v, description = "type a snippet, such as for ${1:i} in $2"})
	editor.add_command(e, "type-over", {run = _cmd_type_over, data = v, description = "type a text in place of some bytes before the cursor: <how many> <text>"})
	editor.add_hook(e, {on_change = _text_changed, data = v})
	_add_keys(e)
	_set_mode(e, v, .Normal)
	return v
}

remove :: proc(v: ^Vim) {
	rope.release(v.pool, v.register)
	rope.release(v.pool, v.system.node)
	for r in v.registers do rope.release(v.pool, r.node)
	_forget_keys(&v.recording)
	_forget_keys(&v.repeatable)
	_forget_keys(&v.macro_buf)
	delete(v.recording)
	delete(v.repeatable)
	delete(v.macro_buf)
	delete(v.jumps)
	delete(v.sel_stack)
	delete(v.surround.tag)
	_folds_destroy(&v.folds)
	delete(v.many.others)
	_snippet_forget(v)
	delete(v.snippet.stops)
	for &m in v.macros {
		_forget_keys(&m)
		delete(m)
	}
	free(v)
}

@(private)
press :: proc(e: ^editor.Editor, data: rawptr, key: keys.Key) {
	v := (^Vim)(data)
	if key.name == .Char && key.mods == {.Alt} {
		// Escape and the next key arriving together look like Alt.
		press(e, v, {name = .Escape})
		_settle(e, v)
		press(e, v, {char = key.char})
		return
	}
	_look_again(e, v)
	defer _see(e, v)
	if _mouse_key(e, v, key) do return
	_many_check(e, v)
	_snippet_check(e, v)
	document, version := e.current, e.current.version
	selecting := _is_visual(v)
	anchor := _position_of(document, min(v.anchor, rope.length(document.text))) if selecting else {}
	was_pressing := v.pressing
	v.pressing = true
	defer v.pressing = was_pressing
	was_recording := v.macro_reg
	if !_is_replaying(v) do v.pair, v.done = .None, {}
	if !v.repeating do append(&v.recording, _recorded(key, v.pair, v.done))

	if _is_escape(e, key) {
		_escape(e, v)
	} else if v.mode == .Insert {
		_insert_key(e, v, key)
		if n := len(v.recording); n > 0 && !_is_replaying(v) {
			last := v.recording[n - 1]
			v.recording[n - 1] = _recorded(key, v.pair, v.done)
			_forget_key(last)
		}
	} else {
		_command_key(e, v, key)
	}

	if was_recording != 0 && v.macro_reg == was_recording && v.macro_depth == 0 {
		append(&v.macro_buf, _recorded(key, v.pair, v.done))
	}

	if e.current == document && e.current.version != version {
		v.changed = true
		if selecting && _is_visual(v) {
			// Such as Ctrl-r: the selection stays, and its beginning follows.
			v.anchor = _offset_of(document, anchor)
			clear(&v.sel_stack)
		}
	}
	_finish(v)
}

// _finish keeps the keys of a command that is over for the dot, if it changed
// text. Not when they were for a selection of the mouse, or had a paste in them
// that did not happen.
@(private)
_finish :: proc(v: ^Vim) {
	if !_idle(v) do return
	if !v.repeating {
		if v.changed && !v.only_now && len(v.recording) > 0 do v.recording, v.repeatable = v.repeatable, v.recording
		_forget_keys(&v.recording)
		v.only_now = false
	}
	v.changed = false
}

@(private)
_is_escape :: proc(e: ^editor.Editor, key: keys.Key) -> bool {
	if key.name == .Escape do return true // with Shift or Ctrl too
	binding, _ := editor.find_key(e, editor.NORMAL, {keys.stroke_of(key)})
	return binding != nil && binding.kind == .Built_In && Act(binding.id) == .Escape
}

@(private)
_escape :: proc(e: ^editor.Editor, v: ^Vim) {
	d := e.current
	idle_normal := _idle(v) && !v.many.on // else it only leaves the other cursors
	_many_drop(v)
	if v.mode == .Insert {
		repeated := _repeat_below(e, v) // still part of the insert's undo step
		buffer.group_end(&d.buffer)
		t := text_of(e)
		if !repeated && d.view.cursor > layout.text_start(t.flow, line_of(&t, d.view.cursor)) {
			editor.move(d, glyph.prev(d.text, d.view.cursor))
		}
	}
	_reset(v)
	_set_mode(e, v, .Normal)
	if idle_normal && d.source.stop != nil && d.source.stop(d.source_state) do return
	if idle_normal && d.source.dismissable && len(e.documents) > 1 {
		if editor.modified(d) {
			editor.fail(e, "Unsaved changes (:bd! throws them away)")
		} else {
			editor.close_document(e, d)
		}
	}
}

// _mouse_key handles the mouse and reports whether key was one. A place on
// the screen means nothing later, so neither . nor macros record it.
@(private)
_mouse_key :: proc(e: ^editor.Editor, v: ^Vim, key: keys.Key) -> bool {
	d := e.current
	#partial switch key.name {
	case .Mouse_Drag:
		_drag(e, v, key.row, key.col)
		return true
	case .Mouse_Release:
		_drag_end(e, v)
		return true
	case .Mouse_Scroll_Up, .Mouse_Scroll_Down, .Mouse_Click:
		// The cursor goes elsewhere: what was offered or selected is not there.
		_cancel_completion(e)
		if e.popup.active do editor.popup_close(e)
		v.snippet.fresh, v.snippet.choosing = false, false
	}
	#partial switch key.name {
	case .Mouse_Scroll_Up:
		editor.scroll(e, -WHEEL_ROWS)
	case .Mouse_Scroll_Down:
		editor.scroll(e, WHEEL_ROWS)
	case .Mouse_Click:
		// The pane that is left must not keep showing a selection.
		d.view.selection = {}
		_many_drop(v)
		v.drag = {}
		if !editor.click_at(e, key.row, key.col) do return true
		v.drag.from = _position_of(e.current, e.current.view.cursor)
		if v.mode != .Insert do _set_mode(e, v, .Normal)
	case:
		return false
	}
	_reset(v)
	v.block_insert = {}
	v.snippet.cursor = e.current.view.cursor
	#partial switch v.mode {
	case .Insert: // a move ends the undo step
		buffer.group_end(&d.buffer)
		buffer.group_begin(&e.current.buffer)
	case .Normal: // the command half typed was given up
		v.only_now = false
		_forget_keys(&v.recording)
	}
	return true
}

@(private)
_reset :: proc(v: ^Vim) {
	v.count, v.op_count, v.operator, v.reg_name = 0, 0, 0, 0
	v.waiting, v.typed = .None, 0
}

// _cancel_completion drops the completion that is about to be offered, if
// there is a feature that offers any.
@(private)
_cancel_completion :: proc(e: ^editor.Editor) {
	if "lsp-complete-cancel" in e.commands do editor.run(e, "lsp-complete-cancel")
}

@(private)
_set_mode :: proc(e: ^editor.Editor, v: ^Vim, mode: Mode) {
	if mode != .Insert {
		_snippet_end(e, v)
		_cancel_completion(e)
		if e.popup.active do editor.popup_close(e)
	}
	if mode == .Normal || mode == .Insert do clear(&v.sel_stack)
	else do v.selecting = e.current.id
	v.mode = mode
	e.mode = MODE_NAMES[mode]
	e.shape = .Bar if mode == .Insert else .Block
	if mode == .Insert do buffer.group_begin(&e.current.buffer)
}

// _settle keeps the cursor on a character outside insert mode and shows the
// selection and the bracket that belongs to the one under the cursor.
@(private)
_settle :: proc(e: ^editor.Editor, data: rawptr) {
	v := (^Vim)(data)
	d := e.current
	_look_again(e, v)
	defer _see(e, v)
	_many_check(e, v)
	_snippet_check(e, v)
	t := text_of(e)
	line := line_of(&t, d.view.cursor)
	start, end := layout.text_start(t.flow, line), line_end(&t, line)
	if v.mode != .Insert && end > start do end = glyph.prev(d.text, end)
	if at := clamp(d.view.cursor, start, end); at != d.view.cursor do d.view.cursor = at

	d.view.selection = _snippet_selection(v)
	if v.mode == .Visual || v.mode == .Visual_Line {
		start, end, _ = _selected(e, v, &t)
		d.view.selection = {start, end}
	}
	_show_block(e, v, &t)
	_show_cursors(e, v, &t)
	_show_brackets(e, d)
	if e.previous != nil && e.previous != d {
		_show(e.previous, CURSORS_LAYER, nil)
		_show(e.previous, BLOCK_LAYER, nil)
		_show(e.previous, BRACKET_LAYER, nil)
	}
}

// _show replaces the spans of layer. A layer left empty keeps its memory, so
// a cursor that crosses brackets does not allocate each time.
@(private)
_show :: proc(d: ^editor.Document, layer: string, spans: []editor.Span) {
	if len(spans) > 0 {
		editor.set_spans(d, layer, d.version, spans)
		return
	}
	for &existing in d.layers do if existing.name == layer do clear(&existing.spans)
}
