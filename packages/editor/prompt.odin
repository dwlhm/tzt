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
	active:   bool,
	label:    string,
	text:     [dynamic]u8,
	submit:   proc(e: ^Editor, data: rawptr, text: string),
	complete: proc(e: ^Editor, data: rawptr, text: string) -> string, // for Tab; nil: Tab does nothing
	data:     rawptr,
	history:  map[string]Prompt_History,
	browsing: int, // index into current label history, or len(entries) for draft
	draft:    [dynamic]u8,
}

// ask opens the prompt. complete returns the longer text for Tab, valid until
// temporary memory is freed, or "" when it has none.
ask :: proc(
	e: ^Editor,
	label: string,
	data: rawptr,
	submit: proc(e: ^Editor, data: rawptr, text: string),
	complete: proc(e: ^Editor, data: rawptr, text: string) -> string = nil,
) {
	clear(&e.prompt.text)
	clear(&e.prompt.draft)
	e.prompt.active, e.prompt.label = true, label
	e.prompt.data, e.prompt.submit, e.prompt.complete = data, submit, complete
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
_press_prompt :: proc(e: ^Editor, key: keys.Key) {
	p := &e.prompt
	#partial switch key.name {
	case .Escape:
		p.active = false
	case .Up:
		_history_up(e)
	case .Down:
		_history_down(e)
	case .Tab:
		if p.complete == nil do return
		if text := p.complete(e, p.data, string(p.text[:])); text != "" do _set_prompt_text(p, text)
	case .Enter:
		label, text := p.label, strings.clone(string(p.text[:]), context.temp_allocator)
		p.active = false
		_record_prompt(e, label, text)
		p.submit(e, p.data, text)
	case .Backspace:
		if len(p.text) == 0 {
			p.active = false
			return
		}
		_, size := utf8.decode_last_rune(p.text[:])
		remove_range(&p.text, len(p.text) - size, len(p.text))
	case .Paste:
		for c in transmute([]u8)key.text do if c >= ' ' && c != 0x7f do append(&p.text, c)
	case .Char:
		switch {
		case key.mods == {.Ctrl} && key.char == 'c':
			p.active = false
		case key.mods == {.Ctrl} && key.char == 'u':
			clear(&p.text)
		case key.mods == {}:
			bytes, size := utf8.encode_rune(key.char)
			append(&p.text, ..bytes[:size])
		}
	}
}

@(private)
CONSENT_KEYS :: "Do this? y: yes  j/k: scroll  any other key: no"

// Consent shows the plan of a save as text and waits for a yes.
Consent :: struct {
	active:   bool,
	document: ^Document,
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
		document = d,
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
	f := layout.Flow{c.plan, max(e.display.columns, 1), nil}
	switch {
	case key.char == 'j' || key.name == .Down:
		if below, ok := layout.row_below(f, layout.row_start(f, c.view.cursor)); ok do c.view.cursor = below
	case key.char == 'k' || key.name == .Up:
		if above, ok := layout.row_above(f, layout.row_start(f, c.view.cursor)); ok do c.view.cursor = above
	case key.char == 'y':
		plan := make([]u8, rope.length(c.plan), context.temp_allocator)
		d, quit := c.document, c.quit
		agreed := string(rope.read(c.plan, 0, plan))
		_close_consent(e)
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
