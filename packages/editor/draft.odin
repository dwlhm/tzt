package editor

// Whose text a document is. What is before Document.draft is a Readout: a
// program wrote it, and the person reads it. What is from there on is the Draft
// of the person, who edits it and saves it. Only the edits of the person are
// refused in a Readout; a program goes on writing with change_document,
// append_text and insert_text, and the draft moves with the text above it.

import "tzt:buffer"
import "tzt:rope"

// READOUT is the draft of a document that has none.
READOUT :: max(int)

// _valid_draft tells whether start is READOUT or the start of a line in text.
@(private)
_valid_draft :: proc(text: ^rope.Node, start: int) -> bool {
	if start == READOUT || start == 0 do return true
	if start < 0 || start > rope.length(text) do return false
	prev: [1]u8
	return rope.read(text, start - 1, prev[:])[0] == '\n'
}

// set_draft has the Draft start at start, which is the start of a line, or
// nowhere with READOUT. What was typed so far is no step of the history any
// more: undo would change what is a Readout now.
set_draft :: proc(d: ^Document, start: int) {
	assert(_valid_draft(d.text, start), "editor: a draft must start at a line")
	d.draft = start
	typing := d.group != .None
	buffer.forget_steps(&d.buffer)
	if typing do buffer.group_begin(&d.buffer)
}

// refuses tells whether the person may not change the document in view from at
// on, and says so. To be asked before anything else is done for an edit.
//
// Who presses keys that were recorded or mapped stops when e.refusals grew: the
// next ones may be text for the edit, and would act as commands instead.
refuses :: proc(e: ^Editor, at: int) -> bool {
	d := e.current
	if at >= d.draft && d.draft != READOUT do return false
	e.refusals += 1
	_drop_mapped(e)
	if d.draft == READOUT do fail(e, "This is read-only")
	else do fail(e, "This part is read-only: the Draft is below it")
	return true
}

// typing_place returns where typing starts when it is asked for at the cursor:
// from a Readout that is the end of the Draft below it.
typing_place :: proc(d: ^Document) -> int {
	cursor := d.view.cursor
	if d.draft == READOUT do return cursor
	if cursor < d.draft do return rope.length(d.text)
	return d.source.entry(d.source_state, d.text, d.draft, cursor) if d.source.entry != nil else cursor
}

// _kept_line returns the line break to put at the end when edits would leave
// nothing of a Draft below a Readout, else nil: the cursor needs a line there,
// or nobody could type in it again. The caller releases it.
@(private)
_kept_line :: proc(e: ^Editor, d: ^Document, edits: []buffer.Edit) -> ^rope.Node {
	if d.draft == 0 || len(edits) == 0 do return nil
	left := rope.length(d.text) - d.draft
	for edit in edits do left += rope.length(edit.text) - (edit.end - edit.start)
	return rope.from_bytes(&e.pool, transmute([]u8)string("\n")) if left == 0 else nil
}

// _carry_draft keeps the draft with its text after edits that a program made.
// Those above it cannot be undone: the Draft would start elsewhere then.
@(private)
_carry_draft :: proc(d: ^Document, edits: []buffer.Edit) {
	if d.draft == READOUT {
		set_draft(d, READOUT)
		return
	}
	if len(edits) == 0 || edits[0].start >= d.draft do return
	grown := 0
	for edit in edits {
		if edit.start >= d.draft do break
		grown += rope.length(edit.text) - (min(edit.end, d.draft) - edit.start)
	}
	next := d.draft + grown
	if !_valid_draft(d.text, next) do next = rope.line_start(d.text, rope.line_of(d.text, next))
	set_draft(d, next)
}
