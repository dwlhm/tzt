package editor

// The kernel and its public API. It knows documents, views, commands, prompts
// and sources; what those are used for is up to the features.

import "core:fmt"
import "core:strings"
import "tzt:buffer"
import "tzt:glyph"
import "tzt:jobs"
import "tzt:keys"
import "tzt:layout"
import "tzt:rope"
import "tzt:screen"

Editor :: struct {
	pool:      rope.Pool,
	display:   screen.Screen,
	jobs:      jobs.Queue,
	documents:      [dynamic]^Document,
	documents_made: u64,
	current:      ^Document,
	previous:     ^Document, // the one shown before current
	root_pane:    ^Split_Node,
	active_pane:  ^Split_Node,
	next_pane_id: int,
	theme:        Theme,
	options:      Options,
	quit:         bool,
	clipboard:    [dynamic]u8, // text for the system clipboard, taken by the host
	clipboard_read: Clipboard_Read,
	outside:      Outside, // see run_outside

	// What features plug in.
	sources:   [dynamic]Source,
	commands:  map[string]Command,
	hooks:     [dynamic]Hook,
	keyboard:  Keyboard,
	keymap:    Keymap,
	gutter:   Gutter,
	highlight: Highlight,
	pictures:  Pictures,
	graphics:  Graphics,
	status:    proc(e: ^Editor, s: ^Status), // fills the status line with status_add
	mode:      string,
	shape:     screen.Cursor_Shape,

	prompt:    Prompt,
	popup:     Popup,
	hint:      Hint,
	cursor_rows: [2]int, // first and last screen row of the line with the cursor, as last drawn
	consent:   Consent,
	hold:      Hold,
	mapped:    bool, // the key being pressed is what a map stands for
	refusals:  u64, // counts them, for who presses keys of its own, see refuses
	timers:       [dynamic]Timer,
	timers_armed: u64,
	lists_shown:  u64, // counts them, for Document.listed
	activity:     Activity, // see set_activity
	message:   Message,
}

Document :: struct {
	using buffer: buffer.Buffer,
	path:         string, // "" until it is saved somewhere
	source:       Source,
	source_state: rawptr,
	draft:        int, // where the text of the person starts, see draft.odin; 0: all of it
	saved:        u64, // the buffer state the outside world has
	saving:       bool,
	then_quit:    bool, // when saving is done
	view:         View,
	layers:       [dynamic]Span_Layer,
	notes:        [dynamic]Note_Layer,
	signs:        [dynamic]Sign_Layer,
	hidden_sets:  [dynamic]^Hidden_Set, // what the views of this document hide
	hook_version: u64,
	id:           u64, // no other document has or had it
	saves:        u64, // counts what was written, wherever to
	reload:       u64, // the ticket of the last reload_document
	listed:       u64, // for a list: higher than that of every list in focus before it
	followed:     bool, // something was opened from it since its text was made
	notice:       string, // shown in the status line until it is replaced; see set_notice
	place:        string, // what the document is part of, for the status line; see set_place
	traits:       [2]string, // how it is set up, for the status line; see set_traits
	decor:        Decor, // see set_decor
	measure:      int, // the most columns a row takes, for text that is read; 0: as many as there are
	bare:         bool, // no gutter label: its lines are nobody's business
	// Text is being added at the end. A cursor that waits on the last line does
	// not ask to see that line without decor.
	growing:      bool,
	look:         Look, // at the last on_look
}

// Look is what decor may depend on besides the text and the theme.
Look :: struct {
	width: int, // of a row, in the narrowest pane that shows the document
	emoji: bool,
}

Auto_Complete_Mode :: enum {
	Auto,
	Manual,
	Off,
}

Options :: struct {
	tab_width:       int,
	expand_tab:      bool,
	relative_number: bool,
	wrap:            bool,
	auto_complete:   Auto_Complete_Mode,
	auto_pair:       bool, // typing ( types ), too
	emoji:           bool, // in decor; else signs of one column
	decor:           bool, // false: every text is shown as it is
}

View :: struct {
	cursor:        int,
	top:           int, // start of the first row shown
	left_col:      int, // first column shown when options.wrap is false
	selection:     [2]int, // bytes shown as selected
	wanted_column: int, // kept while moving over shorter lines
	column_known:  bool,
	hidden:        ^Hidden_Set, // nil: every line is shown; owned by the document
	under:         ^Hidden_Set, // of another owner; hides lines again once hidden is cleared
}

Command :: struct {
	run:         proc(e: ^Editor, data: rawptr, arguments: string, force: bool),
	data:        rawptr,
	description: string, // what it does, for people; a constant
}

Hook :: struct {
	on_open:   proc(e: ^Editor, data: rawptr, d: ^Document),
	on_change: proc(e: ^Editor, data: rawptr, d: ^Document),
	on_save:   proc(e: ^Editor, data: rawptr, d: ^Document),
	// What a save changed besides the document's own file, see note_written.
	// It is also called for a save that failed half way.
	on_write:  proc(e: ^Editor, data: rawptr, paths: []string),
	on_close:  proc(e: ^Editor, data: rawptr, d: ^Document),
	// Before a pane draws d, with d.view as that pane shows it. It runs in
	// every frame, so it must be fast; changes to d.view are dropped. The rows
	// are known by then, so the text, its decor and what is hidden must stay.
	on_view:   proc(e: ^Editor, data: rawptr, d: ^Document),
	// Before a frame that shows d for the first time or with another d.look,
	// which is the new one already. This is the time to make its decor again.
	on_look:   proc(e: ^Editor, data: rawptr, d: ^Document),
	// After every key, timer and batch of finished jobs, last of all: anything
	// may have changed, so it must find out fast that nothing did.
	on_settle: proc(e: ^Editor, data: rawptr),
	data:      rawptr,
}

// Keyboard gets every key the kernel does not need itself.
Keyboard :: struct {
	press:  proc(e: ^Editor, data: rawptr, key: keys.Key),
	settle: proc(e: ^Editor, data: rawptr), // after anything may have moved the cursor
	data:   rawptr,
}

Message :: struct {
	bytes: [512]u8,
	text:  string,
	error: bool,
}

init :: proc(e: ^Editor) -> bool {
	rope.pool_init(&e.pool)
	jobs.init(&e.jobs) or_return
	e.theme = default_theme()
	e.options = {tab_width = glyph.TAB_STOP, wrap = true, auto_complete = .Auto, auto_pair = true, emoji = true, decor = true}
	e.shape = .Block
	e.graphics.cell = CELL
	_init_panes(e, _new_document(e, "", {}, nil, nil))
	return true
}

// abandon asks what runs outside the editor to end, for a host that exits
// without waiting for it.
abandon :: proc(e: ^Editor) {
	jobs.cancel_all(&e.jobs)
}

// destroy waits for running jobs; a host that must not wait uses abandon and
// just exits.
destroy :: proc(e: ^Editor) {
	jobs.finish(&e.jobs)
	_free_split_tree(e.root_pane)
	e.root_pane = nil
	e.active_pane = nil
	for d in e.documents do _free_document(d)
	delete(e.documents)
	delete(e.sources)
	delete(e.commands)
	delete(e.hooks)
	delete(e.keymap.bindings)
	delete(e.clipboard)
	_free_outside(e)
	delete(e.activity.text)
	_destroy_graphics(&e.graphics)
	if e.prompt.active do _close_prompt(e)
	destroy_prompt(&e.prompt)
	popup_close(e)
	delete(e.popup.items)
	hint_close(e)
	_drop_held(e)
	delete(e.hold.keys)
	_close_consent(e)
	_destroy_timers(e)
	screen.destroy(&e.display)
	jobs.destroy(&e.jobs)
	rope.pool_destroy(&e.pool)
}

// add_command stops the program when name is taken or there is no description:
// people find commands by it.
add_command :: proc(e: ^Editor, name: string, command: Command) {
	assert(name not_in e.commands, "editor: command name taken")
	fmt.assertf(command.description != "", "editor: command %s has no description", name)
	e.commands[name] = command
}

// Commands is a table of commands. A constant of this type beside the add of a
// feature says all there is to know about them.
Commands :: []struct {
	text: string, // "names: description"; a command with several names has spaces between them
	run:  proc(e: ^Editor, data: rawptr, arguments: string, force: bool),
}

// add_commands adds a table of commands, as add_command does. All of them get
// data. The texts are kept, not copied: use constants.
add_commands :: proc(e: ^Editor, data: rawptr, table: Commands) {
	for line in table {
		names, _, description := strings.partition(line.text, ": ")
		for name in strings.split_iterator(&names, " ") do add_command(e, name, {line.run, data, description})
	}
}

add_hook :: proc(e: ^Editor, hook: Hook) {
	append(&e.hooks, hook)
}

run :: proc(e: ^Editor, name: string, arguments := "", force := false) -> bool {
	command, ok := e.commands[name]
	if !ok {
		fail(e, "Unknown command: %s", name)
		return false
	}
	command.run(e, command.data, arguments, force)
	return true
}

say :: proc(e: ^Editor, format: string, args: ..any) {
	e.message.text = fmt.bprintf(e.message.bytes[:], format, ..args)
	e.message.error = false
}

fail :: proc(e: ^Editor, format: string, args: ..any) {
	say(e, format, ..args)
	e.message.error = true
}

// press handles one key. Keys pressed while the editor holds are kept in
// order and handled afterwards; Escape gives up the wait instead.
press :: proc(e: ^Editor, key: keys.Key) {
	if e.hold.active {
		_press_held(e, key)
	} else {
		_route(e, key)
	}
	_settle(e)
}

// collect takes in finished jobs. With wait it blocks until one finishes.
collect :: proc(e: ^Editor, wait := false) {
	jobs.collect(&e.jobs, wait)
	_settle(e) // before held keys act on what a job may have brought into view
	_release_held(e)
}

@(private)
_settle :: proc(e: ^Editor) {
	_note_list(e)
	reveal_cursor(e)
	if e.keyboard.settle != nil do e.keyboard.settle(e, e.keyboard.data)
	for d in e.documents do _notify_change(e, d)
	for hook in e.hooks do if hook.on_settle != nil do hook.on_settle(e, hook.data)
}

@(private)
_fire_open :: proc(e: ^Editor, d: ^Document) {
	d.hook_version = d.version
	for hook in e.hooks do if hook.on_open != nil do hook.on_open(e, hook.data, d)
}

@(private)
_notify_change :: proc(e: ^Editor, d: ^Document) {
	if d == nil || d.version == d.hook_version do return
	d.hook_version = d.version
	for hook in e.hooks do if hook.on_change != nil do hook.on_change(e, hook.data, d)
}

@(private)
_fire_save :: proc(e: ^Editor, d: ^Document) {
	for hook in e.hooks do if hook.on_save != nil do hook.on_save(e, hook.data, d)
}

@(private)
_fire_close :: proc(e: ^Editor, d: ^Document) {
	for hook in e.hooks do if hook.on_close != nil do hook.on_close(e, hook.data, d)
}

// _fire_view lends d the view of the pane about to be drawn: panes that show
// the same document each have their own.
@(private)
_fire_view :: proc(e: ^Editor, d: ^Document, view: View) {
	own := d.view
	defer d.view = own
	for hook in e.hooks do if hook.on_view != nil {
		d.view = view
		hook.on_view(e, hook.data, d)
	}
}

show :: proc(e: ^Editor, d: ^Document) {
	if d == e.current {
		if e.active_pane != nil {
			e.active_pane.pane.document = d
			e.active_pane.pane.view = d.view
		}
		return
	}
	_sync_active_to_pane(e)
	buffer.group_end(&d.buffer)
	e.previous = e.current
	e.current = d
	if e.active_pane != nil {
		e.active_pane.pane.document = d
		e.active_pane.pane.view = d.view
	}
}

// set_notice says something about d that stays true for a while, unlike a
// message, which the next key takes away. "" takes it back.
set_notice :: proc(d: ^Document, text: string) {
	_replace(&d.notice, text)
}

// set_place says what d is part of, such as a branch. "" takes it back.
set_place :: proc(d: ^Document, text: string) {
	_replace(&d.place, text)
}

// set_traits says how d is set up, such as who answers in it. What wants
// attention stands behind the rest. "" takes either back.
set_traits :: proc(d: ^Document, text, attention: string) {
	_replace(&d.traits[0], text)
	_replace(&d.traits[1], attention)
}

// Activity is what goes on out of sight, for the status line of every document.
Activity :: struct {
	sign:     string, // before text, unless emoji are off; not copied
	text:     string, // "": nothing
	urgent:   bool, // it waits for the person
	document: u64, // which shows it by itself, or 0
}

set_activity :: proc(e: ^Editor, activity: Activity) {
	text := e.activity.text
	_replace(&text, activity.text)
	e.activity = activity
	e.activity.text = text
}

@(private)
_replace :: proc(old: ^string, text: string) {
	if old^ == text do return
	delete(old^)
	old^ = strings.clone(text) if text != "" else ""
}

modified :: proc(d: ^Document) -> bool {
	return d.draft != READOUT && d.state != d.saved
}

// mark_modified makes d count as modified until it is saved, whatever is
// undone, for text that append_text added and that would be missed.
mark_modified :: proc(d: ^Document) {
	d.saved = max(u64) // no state gets there
}

flow :: proc(e: ^Editor, d: ^Document) -> layout.Flow {
	cols := e.display.columns
	if e.active_pane != nil && e.active_pane.pane.document == d && e.active_pane.pane.rect.cols > 0 {
		cols = e.active_pane.pane.rect.cols
	}
	return _flow_for(e, d, &d.view, cols)
}

// change edits the document in view for the person and puts the cursor at
// cursor. It is refused, and returns false, where the text is not a Draft.
change :: proc(e: ^Editor, start, end: int, text: ^rope.Node, cursor: int) -> bool {
	return change_all(e, {{start, end, text}}, cursor)
}

// change_all makes several edits as one step, or none of them when one is
// refused; offsets are those before any of them.
change_all :: proc(e: ^Editor, edits: []buffer.Edit, cursor: int) -> bool {
	d := e.current
	if len(edits) > 0 && refuses(e, edits[0].start) do return false // they are in order
	line := _kept_line(e, d, edits)
	defer rope.release(&e.pool, line)
	edits := edits
	if line != nil {
		all := make([]buffer.Edit, len(edits) + 1, context.temp_allocator)
		copy(all, edits)
		all[len(edits)] = {rope.length(d.text), rope.length(d.text), line}
		edits = all
	}
	err := buffer.apply(&d.buffer, d.version, edits)
	assert(err == .None, "editor: edit does not fit the document")
	move(d, cursor)
	_notify_change(e, d)
	return true
}

// change_document is change_all for any document, in focus or not, when it is
// not the person at the cursor who edits: the cursors stay with the text they
// are at. Where that is replaced they keep their line and column. Nothing is
// refused.
change_document :: proc(e: ^Editor, d: ^Document, edits: []buffer.Edit) {
	old := rope.retain(d.text)
	defer rope.release(&e.pool, old)
	err := buffer.apply(&d.buffer, d.version, edits)
	assert(err == .None, "editor: edit does not fit the document")
	_carry_draft(d, edits)
	for view in _views(e, d) {
		view.cursor = _carried(old, d.text, edits, min(view.cursor, rope.length(old)))
		view.column_known = false
	}
	_notify_change(e, d)
}

// _carried returns where in new, which edits made of old, the place at is.
@(private)
_carried :: proc(old, new: ^rope.Node, edits: []buffer.Edit, at: int) -> int {
	grown := 0
	for edit in edits {
		if edit.end <= at {
			grown += rope.length(edit.text) - (edit.end - edit.start)
			continue
		}
		if edit.start >= at do break
		start := edit.start + grown
		end := start + rope.length(edit.text)
		line := rope.line_of(old, at)
		column := at - rope.line_start(old, line)
		line = min(line - rope.line_of(old, edit.start) + rope.line_of(new, start), rope.line_of(new, end))
		return glyph.floor(new, clamp(min(rope.line_start(new, line) + column, rope.line_end(new, line)), start, end))
	}
	return at + grown
}

insert :: proc(e: ^Editor, start, end: int, text: string) -> bool {
	node := rope.from_bytes(&e.pool, transmute([]u8)text)
	defer rope.release(&e.pool, node)
	return change(e, start, end, node, start + len(text))
}

move :: proc(d: ^Document, offset: int) {
	d.view.cursor = clamp(offset, 0, rope.length(d.text))
	d.view.column_known = false
}

// word_at_cursor returns the word the cursor of d is on, "" when it is on none
// or on one too long to be a word. It is valid until temporary memory is freed.
word_at_cursor :: proc(d: ^Document) -> string {
	r := glyph.Reader{text = d.text}
	start, end := d.view.cursor, d.view.cursor
	for {
		cluster := glyph.at(&r, end)
		if len(cluster) == 0 || glyph.class(cluster) != .Word || end - start > glyph.MAX_BYTES do break
		end += len(cluster)
	}
	if start == end do return ""
	for start > 0 && end - start <= 2 * glyph.MAX_BYTES {
		before := glyph.prev(d.text, start)
		if glyph.class(glyph.at(&r, before)) != .Word do break
		start = before
	}
	if end - start > 2 * glyph.MAX_BYTES do return ""
	return string(rope.read(d.text, start, make([]u8, end - start, context.temp_allocator)))
}

// append_text adds text at the end of a document that shows output, such as a
// log. Cursors and scrolling stay, it does not become modified, and undo knows
// nothing of it: what the person typed is undone around it. Spans and notes set
// for the text so far stay valid. on_change runs once per key or batch of
// finished jobs, not for every call.
// With follow every view whose cursor is on the last line goes on to the new
// last line.
append_text :: proc(e: ^Editor, d: ^Document, text: string, follow := false) {
	if len(text) == 0 do return
	node := rope.from_bytes(&e.pool, transmute([]u8)text)
	defer rope.release(&e.pool, node)
	before := d.version
	last := layout.last_line(d.text)
	buffer.extend(&d.buffer, node)
	if follow do for view in _views(e, d) {
		if rope.line_of(d.text, view.cursor) < last do continue
		view.cursor = layout.text_start({text = d.text, width = 1, margin = d.source.margin}, layout.last_line(d.text))
		view.column_known = false
	}
	for &layer in d.layers do if layer.version == before do layer.version = d.version
	for &layer in d.notes do if layer.version == before do layer.version = d.version
}

// insert_text is append_text for a place further up: at starts a line. Cursors
// and what is on the screen stay with the text they are at.
insert_text :: proc(e: ^Editor, d: ^Document, at: int, text: string) {
	if len(text) == 0 do return
	node := rope.from_bytes(&e.pool, transmute([]u8)text)
	defer rope.release(&e.pool, node)
	buffer.extend_at(&d.buffer, at, node)
	if d.draft != READOUT && at < d.draft do d.draft += len(text)
	for view in _views(e, d) {
		if view.cursor >= at do view.cursor += len(text)
		if view.top > at do view.top += len(text)
		view.column_known = false
	}
}

@(private)
_route :: proc(e: ^Editor, key: keys.Key) {
	// The end of a click is no answer to what the click or a key brought up.
	if (e.consent.active || e.prompt.active) && (key.name == .Mouse_Drag || key.name == .Mouse_Release) do return
	e.message.text = ""
	e.message.error = false
	switch {
	case e.consent.active:
		_press_consent(e, key)
	case e.prompt.active:
		_press_prompt(e, key)
	case e.keyboard.press != nil:
		e.keyboard.press(e, e.keyboard.data, key)
	}
}

// new_scratch opens or refreshes a virtual document with path, sets its text
// to bytes, marks it unmodified, and shows it. Returns nil if an existing
// scratch document with path is currently being saved. Without shown a new one
// waits among the others until somebody shows it. draft is where the person can
// type: everywhere, or with READOUT nowhere.
new_scratch :: proc(e: ^Editor, path: string, source: Source, state: rawptr, bytes: []u8, shown := true, draft := 0) -> ^Document {
	if path != "" {
		for d in e.documents do if d.path == path {
			if d.saving {
				if source.forget != nil && state != nil do source.forget(state)
				fail(e, "Still saving %s", path)
				return nil
			}
			text := rope.from_bytes(&e.pool, bytes)
			buffer.group_end(&d.buffer)
			err := buffer.apply(&d.buffer, d.version, {{0, rope.length(d.text), text}})
			assert(err == .None)
			rope.release(&e.pool, text)
			d.saved = d.state
			if draft != 0 do set_draft(d, draft)
			else do d.draft = 0
			if d.source.forget != nil do d.source.forget(d.source_state)
			d.source = source
			d.source_state = state
			d.followed = false
			move(d, layout.text_start(flow(e, d), 0))
			show(e, d)
			_note_list(e)
			_fire_open(e, d)
			return d
		}
	}
	text := rope.from_bytes(&e.pool, bytes)
	d := _new_document(e, path, source, state, text, draft)
	if shown do show(e, d)
	_note_list(e)
	_fire_open(e, d)
	return d
}

// close_document removes d from e, frees it, and switches to e.previous,
// another open document, or a fresh empty one if it was the last.
// Returns false if d cannot be closed right now.
close_document :: proc(e: ^Editor, d: ^Document) -> bool {
	if d.saving {
		fail(e, "Still saving")
		return false
	}
	idx := -1
	for item, i in e.documents do if item == d {
		idx = i
		break
	}
	if idx < 0 do return false
	ordered_remove(&e.documents, idx)
	if e.previous == d do e.previous = nil
	fallback: ^Document
	switch {
	case e.current != nil && e.current != d:
		fallback = e.current
	case e.previous != nil:
		fallback = e.previous
		e.previous = nil
	case len(e.documents) > 0:
		fallback = e.documents[min(idx, len(e.documents) - 1)]
	case:
		fallback = _new_document(e, "", {}, nil, nil)
	}
	_replace_pane_document(e.root_pane, d, fallback)
	if e.current == d {
		buffer.group_end(&fallback.buffer)
		e.current = fallback
		if e.active_pane != nil {
			e.active_pane.pane.document = fallback
			e.active_pane.pane.view = fallback.view
		}
	}
	_fire_close(e, d)
	_free_document(d)
	return true
}

@(private)
_free_document :: proc(d: ^Document) {
	if d.source.forget != nil do d.source.forget(d.source_state)
	for &layer in d.layers {
		delete(layer.name)
		delete(layer.spans)
	}
	delete(d.layers)
	for &layer in d.notes do _free_note_layer(&layer)
	delete(d.notes)
	for layer in d.signs {
		delete(layer.name)
		delete(layer.signs)
	}
	delete(d.signs)
	for set in d.hidden_sets do _free_hidden(set)
	delete(d.hidden_sets)
	buffer.destroy(&d.buffer)
	delete(d.path)
	delete(d.notice)
	delete(d.place)
	for text in d.traits do delete(text)
	_free_decor(&d.decor)
	free(d)
}

// _new_document takes ownership of text and state.
@(private)
_new_document :: proc(e: ^Editor, path: string, source: Source, state: rawptr, text: ^rope.Node, draft := 0) -> ^Document {
	assert(_valid_draft(text, draft), "editor: a draft must start at a line")
	d := new(Document)
	e.documents_made += 1
	d.id = e.documents_made
	d.path, d.source, d.source_state, d.draft = strings.clone(path), source, state, draft
	buffer.init(&d.buffer, &e.pool, text)
	move(d, layout.text_start({text = text, width = 1, margin = source.margin}, 0))
	append(&e.documents, d)
	return d
}
