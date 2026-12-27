package editor

// The kernel and its public API. It knows documents, views, commands, prompts
// and sources; what those are used for is up to the features.

import "core:fmt"
import "core:strings"
import "core:time"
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
	documents:    [dynamic]^Document,
	current:      ^Document,
	previous:     ^Document, // the one shown before current
	root_pane:    ^Split_Node,
	active_pane:  ^Split_Node,
	next_pane_id: int,
	theme:        Theme,
	options:      Options,
	quit:         bool,
	clipboard:    [dynamic]u8, // text for the system clipboard, taken by the host

	// What features plug in.
	sources:   [dynamic]Source,
	commands:  map[string]Command,
	hooks:     [dynamic]Hook,
	keyboard:  Keyboard,
	gutter:    Gutter,
	status:    proc(e: ^Editor, buf: []u8) -> string,
	mode:      string,
	shape:     screen.Cursor_Shape,

	prompt:    Prompt,
	popup:     Popup,
	consent:   Consent,
	hold:      Hold,
	timer:     Timer,
	message:   Message,
}

Document :: struct {
	using buffer: buffer.Buffer,
	path:         string, // "" until it is saved somewhere
	source:       Source,
	source_state: rawptr,
	saved:        u64, // the buffer state the outside world has
	saving:       bool,
	then_quit:    bool, // when saving is done
	view:         View,
	layers:       [dynamic]Span_Layer,
	notes:        [dynamic]Note_Layer,
	hook_version: u64,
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
}

Timer :: struct {
	active:   bool,
	deadline: time.Tick,
	run:      proc(e: ^Editor, data: rawptr),
	data:     rawptr,
}

View :: struct {
	cursor:        int,
	top:           int, // start of the first row shown
	left_col:      int, // first column shown when options.wrap is false
	selection:     [2]int, // bytes shown as selected
	wanted_column: int, // kept while moving over shorter lines
	column_known:  bool,
}

Command :: struct {
	run:  proc(e: ^Editor, data: rawptr, arguments: string, force: bool),
	data: rawptr,
}

Hook :: struct {
	on_open:   proc(e: ^Editor, data: rawptr, d: ^Document),
	on_change: proc(e: ^Editor, data: rawptr, d: ^Document),
	on_save:   proc(e: ^Editor, data: rawptr, d: ^Document),
	on_close:  proc(e: ^Editor, data: rawptr, d: ^Document),
	// Before a pane draws d, with d.view as that pane shows it. It runs in
	// every frame, so it must be fast; changes to d.view are dropped.
	on_view:   proc(e: ^Editor, data: rawptr, d: ^Document),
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
	e.options = {tab_width = glyph.TAB_STOP, wrap = true, auto_complete = .Auto}
	e.shape = .Block
	_init_panes(e, _new_document(e, "", {}, nil, nil))
	return true
}

// destroy waits for running jobs; a host that must not wait just exits.
destroy :: proc(e: ^Editor) {
	for e.jobs.running > 0 do jobs.collect(&e.jobs, wait = true)
	_free_split_tree(e.root_pane)
	e.root_pane = nil
	e.active_pane = nil
	for d in e.documents do _free_document(d)
	delete(e.documents)
	delete(e.sources)
	delete(e.commands)
	delete(e.hooks)
	delete(e.clipboard)
	if e.prompt.active do _close_prompt(e)
	destroy_prompt(&e.prompt)
	popup_close(e)
	delete(e.popup.items)
	_drop_held(e)
	delete(e.hold.keys)
	_close_consent(e)
	screen.destroy(&e.display)
	jobs.destroy(&e.jobs)
	rope.pool_destroy(&e.pool)
}

add_command :: proc(e: ^Editor, name: string, command: Command) {
	assert(name not_in e.commands, "editor: command name taken")
	e.commands[name] = command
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
	_release_held(e)
	_settle(e)
}

// schedule_timer arms (or resets) a single-shot debounce timer. Zero idle CPU:
// the host passes timeout_ms to poll and only wakes when the deadline arrives.
schedule_timer :: proc(e: ^Editor, delay_ms: int, run: proc(e: ^Editor, data: rawptr), data: rawptr) {
	d := time.Duration(max(delay_ms, 0)) * time.Millisecond
	e.timer = {
		active   = true,
		deadline = time.tick_add(time.tick_now(), d),
		run      = run,
		data     = data,
	}
}

cancel_timer :: proc(e: ^Editor) {
	e.timer.active = false
}

// timeout_ms returns milliseconds until the armed timer fires, or -1 if none.
timeout_ms :: proc(e: ^Editor) -> i32 {
	if !e.timer.active do return -1
	rem := time.tick_diff(time.tick_now(), e.timer.deadline)
	if rem <= 0 do return 0
	return i32((rem + time.Millisecond - 1) / time.Millisecond)
}

// tick fires the armed timer if its deadline has passed (or immediately when force is true).
tick :: proc(e: ^Editor, force := false) {
	if !e.timer.active do return
	if !force && time.tick_diff(time.tick_now(), e.timer.deadline) > 0 do return
	fn, data := e.timer.run, e.timer.data
	e.timer.active = false
	if fn != nil do fn(e, data)
	_settle(e)
}

@(private)
_settle :: proc(e: ^Editor) {
	if e.keyboard.settle != nil do e.keyboard.settle(e, e.keyboard.data)
	for d in e.documents do _notify_change(e, d)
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

modified :: proc(d: ^Document) -> bool {
	return d.state != d.saved
}

flow :: proc(e: ^Editor, d: ^Document) -> layout.Flow {
	cols := e.display.columns
	if e.active_pane != nil && e.active_pane.pane.document == d && e.active_pane.pane.rect.cols > 0 {
		cols = e.active_pane.pane.rect.cols
	}
	return {
		text      = d.text,
		width     = max(cols - _gutter_width_for(e, d, cols), 1),
		margin    = d.source.margin,
		tab_width = e.options.tab_width,
		no_wrap   = !e.options.wrap,
	}
}

// change edits the document in view and puts the cursor at cursor.
change :: proc(e: ^Editor, start, end: int, text: ^rope.Node, cursor: int) {
	change_all(e, {{start, end, text}}, cursor)
}

// change_all makes several edits as one step; offsets are those before any
// of them.
change_all :: proc(e: ^Editor, edits: []buffer.Edit, cursor: int) {
	d := e.current
	err := buffer.apply(&d.buffer, d.version, edits)
	assert(err == .None, "editor: edit does not fit the document")
	move(d, cursor)
	_notify_change(e, d)
}

insert :: proc(e: ^Editor, start, end: int, text: string) {
	node := rope.from_bytes(&e.pool, transmute([]u8)text)
	defer rope.release(&e.pool, node)
	change(e, start, end, node, start + len(text))
}

move :: proc(d: ^Document, offset: int) {
	d.view.cursor = clamp(offset, 0, rope.length(d.text))
	d.view.column_known = false
}

@(private)
_route :: proc(e: ^Editor, key: keys.Key) {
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
// scratch document with path is currently being saved.
new_scratch :: proc(e: ^Editor, path: string, source: Source, state: rawptr, bytes: []u8) -> ^Document {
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
			if d.source.forget != nil do d.source.forget(d.source_state)
			d.source = source
			d.source_state = state
			move(d, layout.text_start(flow(e, d), 0))
			show(e, d)
			_fire_open(e, d)
			return d
		}
	}
	text := rope.from_bytes(&e.pool, bytes)
	d := _new_document(e, path, source, state, text)
	show(e, d)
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
	buffer.destroy(&d.buffer)
	delete(d.path)
	free(d)
}

// _new_document takes ownership of text and state.
@(private)
_new_document :: proc(e: ^Editor, path: string, source: Source, state: rawptr, text: ^rope.Node) -> ^Document {
	d := new(Document)
	d.path, d.source, d.source_state = strings.clone(path), source, state
	buffer.init(&d.buffer, &e.pool, text)
	move(d, layout.text_start({text = text, width = 1, margin = source.margin}, 0))
	append(&e.documents, d)
	return d
}
