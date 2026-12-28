package editor

// The two things the kernel asks: a line of text, and a yes to a plan.

import "core:strings"
import "core:unicode/utf8"
import "tzt:keys"
import "tzt:layout"
import "tzt:rope"

Prompt_History :: struct {
	entries: [dynamic]string, // owned clones, oldest first
}

Prompt :: struct {
	active:    bool,
	label:     string,
	text:      [dynamic]u8,
	submit:    proc(e: ^Editor, data: rawptr, text: string),
	complete:  proc(e: ^Editor, data: rawptr, text: string) -> string, // for Tab; nil: Tab does nothing
	on_change: proc(e: ^Editor, data: rawptr, text: string),
	on_nav:    proc(e: ^Editor, data: rawptr, delta: int) -> bool,
	on_close:  proc(e: ^Editor, data: rawptr),
	data:      rawptr,
	history:   map[string]Prompt_History,
	browsing:  int, // index into current label history, or len(entries) for draft
	draft:     [dynamic]u8,
}

Popup_Anchor :: enum {
	Bottom, // full-width list right above the status bar
	Cursor, // floating box anchored to the active cursor
}

Popup :: struct {
	active:    bool,
	anchor:    Popup_Anchor,
	items:     [dynamic]string,
	selected:  int,
	max_rows:  int,
	preview:   bool,
	navigated: bool,
}

popup_show :: proc(
	e: ^Editor,
	anchor: Popup_Anchor,
	items: []string,
	selected := 0,
	max_rows := 10,
	preview := false,
	navigated := false,
) {
	p := &e.popup
	for item in p.items do delete(item)
	clear(&p.items)
	if len(items) == 0 {
		p.active = false
		p.selected = 0
		p.preview = false
		p.navigated = false
		return
	}
	for item in items do append(&p.items, strings.clone(item))
	p.active = true
	p.anchor = anchor
	p.selected = clamp(selected, 0, len(p.items) - 1)
	p.max_rows = max(max_rows, 1)
	p.preview = preview
	p.navigated = navigated
}

popup_move :: proc(e: ^Editor, delta: int) {
	p := &e.popup
	if !p.active || len(p.items) == 0 do return
	n := len(p.items)
	p.selected = ((p.selected + delta) % n + n) % n
	p.navigated = true
}

popup_selected :: proc(e: ^Editor) -> (item: string, ok: bool) {
	p := &e.popup
	if !p.active || p.selected < 0 || p.selected >= len(p.items) do return "", false
	return p.items[p.selected], true
}

popup_close :: proc(e: ^Editor) {
	p := &e.popup
	for item in p.items do delete(item)
	clear(&p.items)
	p.active = false
	p.selected = 0
	p.preview = false
	p.navigated = false
}

// ask opens the prompt with text typed in already. complete returns the longer
// text for Tab, valid until temporary memory is freed, or "" when it has none.
ask :: proc(
	e: ^Editor,
	label: string,
	data: rawptr,
	submit: proc(e: ^Editor, data: rawptr, text: string),
	complete: proc(e: ^Editor, data: rawptr, text: string) -> string = nil,
	on_change: proc(e: ^Editor, data: rawptr, text: string) = nil,
	on_nav: proc(e: ^Editor, data: rawptr, delta: int) -> bool = nil,
	on_close: proc(e: ^Editor, data: rawptr) = nil,
	text := "",
) {
	if e.prompt.active && e.prompt.on_close != nil {
		e.prompt.on_close(e, e.prompt.data)
	}
	_set_prompt_text(&e.prompt, text)
	clear(&e.prompt.draft)
	e.prompt.active, e.prompt.label = true, label
	e.prompt.data, e.prompt.submit, e.prompt.complete = data, submit, complete
	e.prompt.on_change, e.prompt.on_nav, e.prompt.on_close = on_change, on_nav, on_close
	e.prompt.browsing = _history_len(&e.prompt, label)
}

@(private)
_history_len :: proc(p: ^Prompt, label: string) -> int {
	h, ok := p.history[label]
	if !ok do return 0
	return len(h.entries)
}

@(private)
_history_entry :: proc(p: ^Prompt, label: string, index: int) -> (text: string, ok: bool) {
	h, found := p.history[label]
	if !found || index < 0 || index >= len(h.entries) do return "", false
	return h.entries[index], true
}

@(private)
_set_prompt_text :: proc(p: ^Prompt, text: string) {
	clear(&p.text)
	append(&p.text, ..transmute([]u8)text)
}

@(private)
_history_up :: proc(e: ^Editor) {
	p := &e.prompt
	n := _history_len(p, p.label)
	if n == 0 do return
	if p.browsing > n do p.browsing = n
	if p.browsing == n {
		clear(&p.draft)
		append(&p.draft, ..p.text[:])
	}
	if p.browsing <= 0 do return
	p.browsing -= 1
	text, ok := _history_entry(p, p.label, p.browsing)
	if ok do _set_prompt_text(p, text)
}

@(private)
_history_down :: proc(e: ^Editor) {
	p := &e.prompt
	n := _history_len(p, p.label)
	if n == 0 || p.browsing >= n do return
	p.browsing += 1
	if p.browsing >= n {
		_set_prompt_text(p, string(p.draft[:]))
		clear(&p.draft)
		p.browsing = n
		return
	}
	text, ok := _history_entry(p, p.label, p.browsing)
	if ok do _set_prompt_text(p, text)
}

@(private)
_record_prompt :: proc(e: ^Editor, label, text: string) {
	if text == "" do return
	h, ok := &e.prompt.history[label]
	if !ok {
		e.prompt.history[label] = {}
		h = &e.prompt.history[label]
	}
	if len(h.entries) > 0 && h.entries[len(h.entries) - 1] == text do return
	append(&h.entries, strings.clone(text))
}

destroy_prompt :: proc(p: ^Prompt) {
	for _, &h in p.history {
		for entry in h.entries do delete(entry)
		delete(h.entries)
	}
	delete(p.history)
	delete(p.text)
	delete(p.draft)
}

@(private)
_close_prompt :: proc(e: ^Editor) {
	p := &e.prompt
	cb, data := p.on_close, p.data
	p.active = false
	p.on_change, p.on_nav, p.on_close = nil, nil, nil
	if cb != nil do cb(e, data)
}

@(private)
_press_prompt :: proc(e: ^Editor, key: keys.Key) {
	p := &e.prompt
	changed := false
	#partial switch key.name {
	case .Escape:
		_close_prompt(e)
		return
	case .Up:
		if p.on_nav != nil && p.on_nav(e, p.data, -1) do return
		_history_up(e)
		changed = true
	case .Down:
		if p.on_nav != nil && p.on_nav(e, p.data, 1) do return
		_history_down(e)
		changed = true
	case .Tab:
		if p.complete == nil do return
		if text := p.complete(e, p.data, string(p.text[:])); text != "" {
			_set_prompt_text(p, text)
			changed = true
		}
	case .Enter:
		label, text := p.label, strings.clone(string(p.text[:]), context.temp_allocator)
		submit_fn, close_fn, data := p.submit, p.on_close, p.data
		p.active = false
		p.on_change, p.on_nav, p.on_close = nil, nil, nil
		_record_prompt(e, label, text)
		submit_fn(e, data, text)
		if close_fn != nil do close_fn(e, data)
		return
	case .Backspace:
		if len(p.text) == 0 {
			_close_prompt(e)
			return
		}
		_, size := utf8.decode_last_rune(p.text[:])
		remove_range(&p.text, len(p.text) - size, len(p.text))
		changed = true
	case .Paste:
		for c in transmute([]u8)key.text do if c >= ' ' && c != 0x7f {
			append(&p.text, c)
			changed = true
		}
	case .Char:
		switch {
		case key.mods == {.Ctrl} && key.char == 'c':
			_close_prompt(e)
			return
		case key.mods == {.Ctrl} && key.char == 'n':
			if p.on_nav != nil && p.on_nav(e, p.data, 1) do return
		case key.mods == {.Ctrl} && key.char == 'p':
			if p.on_nav != nil && p.on_nav(e, p.data, -1) do return
		case key.mods == {.Ctrl} && key.char == 'u':
			clear(&p.text)
			changed = true
		case key.mods == {}:
			bytes, size := utf8.encode_rune(key.char)
			append(&p.text, ..bytes[:size])
			changed = true
		}
	}
	if changed && p.active && p.on_change != nil {
		p.on_change(e, p.data, string(p.text[:]))
	}
}

@(private)
CONSENT_KEYS :: "Do this? y: yes  j/k: scroll  any other key: no"

// Consent shows the plan of a save as text and waits for a yes.
Consent :: struct {
	active:   bool,
	document: u64, // its id
	plan:     ^rope.Node,
	view:     View,
	quit:     bool,
	pool:     ^rope.Pool,
}

@(private)
_ask_consent :: proc(e: ^Editor, d: ^Document, plan: string, quit: bool) {
	_close_consent(e)
	e.consent = {
		active   = true,
		document = d.id,
		plan     = rope.from_bytes(&e.pool, transmute([]u8)plan),
		quit     = quit,
		pool     = &e.pool,
	}
	say(e, CONSENT_KEYS)
}

@(private)
_close_consent :: proc(e: ^Editor) {
	if e.consent.plan != nil do rope.release(e.consent.pool, e.consent.plan)
	e.consent = {}
}

@(private)
_press_consent :: proc(e: ^Editor, key: keys.Key) {
	c := &e.consent
	f := layout.Flow{text = c.plan, width = max(e.display.columns, 1)}
	switch {
	case key.char == 'j' || key.name == .Down:
		if below, ok := layout.row_below(f, layout.row_start(f, c.view.cursor)); ok do c.view.cursor = below
	case key.char == 'k' || key.name == .Up:
		if above, ok := layout.row_above(f, layout.row_start(f, c.view.cursor)); ok do c.view.cursor = above
	case key.char == 'y':
		plan := make([]u8, rope.length(c.plan), context.temp_allocator)
		d, quit := document_of_id(e, c.document), c.quit
		agreed := string(rope.read(c.plan, 0, plan))
		_close_consent(e)
		if d == nil {
			fail(e, "Nothing was done: the document was closed")
			return
		}
		_start_save(e, d, d.source, d.path, agreed, false, d.source_state)
		d.then_quit = quit && d.saving
		return
	case:
		_close_consent(e)
		say(e, "Nothing was changed outside the editor")
		return
	}
	say(e, CONSENT_KEYS)
}
