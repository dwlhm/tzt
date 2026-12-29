package vim

// Selecting with the mouse: what was dragged over is selected and, when the
// button goes up, copied.

import "tzt:buffer"
import "tzt:editor"
import "tzt:glyph"
import "tzt:layout"

@(private)
Drag :: struct {
	from:      Position, // where the click was; no document: nowhere
	selecting: bool, // the mouse has left the character clicked on
	typing:    bool, // Insert mode comes back afterwards
}

@(private)
_drag :: proc(e: ^editor.Editor, v: ^Vim, row, col: int) {
	d := e.current
	if v.drag.selecting && v.mode != .Visual do v.drag = {} // a key ended it
	if v.drag.from.document != d.id do return
	editor.drag_to(e, row, col)
	if v.drag.selecting do return
	from := _offset_of(d, v.drag.from)
	if d.view.cursor == from do return

	v.drag.selecting, v.drag.typing = true, v.mode == .Insert
	if v.drag.typing do buffer.group_end(&d.buffer)
	_reset(v)
	v.only_now = true
	t := text_of(e)
	line := line_of(&t, from)
	// While typing the cursor can be behind the last character.
	v.anchor = glyph.prev(d.text, from) if from == line_end(&t, line) && from > layout.text_start(t.flow, line) else from
	_set_mode(e, v, .Visual)
}

// _drag_end copies the selection and keeps showing it, unless it goes back to
// typing, where keys must not act on it.
@(private)
_drag_end :: proc(e: ^editor.Editor, v: ^Vim) {
	drag := v.drag
	v.drag = {}
	d := e.current
	if !drag.selecting || drag.from.document != d.id || v.mode != .Visual do return
	back := Mode.Insert if drag.typing else .Normal
	if d.view.cursor == v.anchor { // it went back to where it began
		v.only_now = false
		_set_mode(e, v, back)
		return
	}
	t := text_of(e)
	start, end, _ := _selected(e, v, &t)
	_reset(v)
	editor.say(e, "Copied")
	_yank(e, v, d.text, start, end, false, copied = true)
	if drag.typing {
		v.only_now = false
		_set_mode(e, v, back)
	}
}
