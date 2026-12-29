package lsp

// Completing words: with what the server offers, or without one with the words
// around the cursor.

import "core:encoding/json"
import "core:fmt"
import "core:slice"
import "core:strings"
import "tzt:editor"
import "tzt:rope"

// Choice is what can be completed to.
@(private)
Choice :: struct {
	text: string, // what the word before the cursor becomes; owned
	body: string, // the snippet that takes its place once it is accepted, or ""; owned
	note: string, // shown beside it; owned
}

@(private)
Completion :: struct {
	doc:     ^editor.Document,
	version: u64,
	start:   int,
	end:     int,
	index:   int,
	preview: bool,
	items:   [dynamic]Choice,
}

// SNIPPET_MARK stands behind the choices that are snippets.
@(private)
SNIPPET_MARK :: " …"

@(private)
AUTO_COMPLETE_TIMER :: "auto-complete"

@(private)
AUTO_COMPLETE_DEBOUNCE_MS :: 100

@(private)
AUTO_COMPLETE_MIN_PREFIX :: 2

@(private)
BUFFER_SCAN_WINDOW :: 32 * 1024

@(private)
AUTO_SCAN_WINDOW :: 16 * 1024

@(private)
_cmd_complete :: proc(_: ^editor.Editor, data: rawptr, _: string, _: bool) {
	_complete_step((^Client)(data), 1)
}

@(private)
_cmd_complete_prev :: proc(_: ^editor.Editor, data: rawptr, _: string, _: bool) {
	_complete_step((^Client)(data), -1)
}

@(private)
_cmd_complete_accept :: proc(_: ^editor.Editor, data: rawptr, _: string, _: bool) {
	c := (^Client)(data)
	d := c.e.current
	x := &c.completion
	if d != nil && x.doc == d && x.index >= 0 && x.index < len(x.items) {
		item := x.items[x.index]
		// It is about the word that was there, not about wherever the cursor is now.
		fits := x.version == d.version && x.end == d.view.cursor
		if fits && item.body != "" {
			_put_snippet(c, x.start, x.end, item.body)
			return
		}
		if fits && x.preview do _type_over(c, x.start, x.end, item.text) // else it is there already
	}
	editor.cancel_timer(c.e, AUTO_COMPLETE_TIMER)
	_clear_completion(c)
}

// TYPE_OVER types a completion; it belongs to the keyboard feature, which can
// then repeat it.
@(private)
TYPE_OVER :: "type-over"

// _type_over puts text in place of [start, end), which ends at the cursor.
@(private)
_type_over :: proc(c: ^Client, start, end: int, text: string) {
	if c.e.mode == editor.INSERT && TYPE_OVER in c.e.commands {
		editor.run(c.e, TYPE_OVER, fmt.tprintf("%d %s", end - start, text))
	} else {
		editor.insert(c.e, start, end, text)
	}
}

@(private)
_cmd_complete_cancel :: proc(_: ^editor.Editor, data: rawptr, _: string, _: bool) {
	c := (^Client)(data)
	editor.cancel_timer(c.e, AUTO_COMPLETE_TIMER)
	_clear_completion(c)
}

// _at_trigger tells whether what was just typed makes the server offer names
// without a word to complete, such as the dot after a value.
@(private)
_at_trigger :: proc(c: ^Client, d: ^editor.Document, prefix_len: int) -> bool {
	if prefix_len > 0 do return false
	s, _ := _asked_about(c, .Completion, quiet = true)
	return s != nil && _trigger_before(d, s.completion_triggers[:]) != ""
}

@(private)
_cmd_complete_auto :: proc(_: ^editor.Editor, data: rawptr, _: string, _: bool) {
	c := (^Client)(data)
	if c.e.options.auto_complete != .Auto do return
	d := c.e.current
	if d == nil do return
	if _complete_from_source(c, d) {
		editor.cancel_timer(c.e, AUTO_COMPLETE_TIMER)
		return
	}
	cursor := d.view.cursor
	word_start := _word_start_before(d, cursor)
	prefix_len := cursor - word_start
	triggered := _at_trigger(c, d, prefix_len)
	if prefix_len < AUTO_COMPLETE_MIN_PREFIX && !triggered {
		editor.cancel_timer(c.e, AUTO_COMPLETE_TIMER)
		_clear_completion(c)
		return
	}
	// Fast path: extending the same word filters cached items in-place (0 scan, 0 IPC).
	if !triggered && c.completion.preview && c.completion.doc == d &&
	   c.completion.start == word_start && cursor > c.completion.end && len(c.completion.items) > 0 {
		pbuf := make([]u8, prefix_len, context.temp_allocator)
		prefix := string(rope.read(d.text, word_start, pbuf))
		write_i := 0
		for item in c.completion.items {
			if _goes_on_from(item, prefix) {
				c.completion.items[write_i] = item
				write_i += 1
			} else {
				_free_choice(item)
			}
		}
		resize(&c.completion.items, write_i)
		editor.cancel_timer(c.e, AUTO_COMPLETE_TIMER)
		if write_i == 0 {
			_clear_completion(c)
			return
		}
		c.completion.end = cursor
		c.completion.version = d.version
		c.completion.index = 0
		_show_choices(c)
		return
	}
	_clear_completion(c)
	editor.schedule_timer(c.e, AUTO_COMPLETE_TIMER, AUTO_COMPLETE_DEBOUNCE_MS, _on_auto_complete_timer, c)
}

@(private)
_on_auto_complete_timer :: proc(e: ^editor.Editor, data: rawptr) {
	c := (^Client)(data)
	if e.options.auto_complete != .Auto || e.mode != editor.INSERT do return
	d := e.current
	if d == nil do return
	prefix_len := d.view.cursor - _word_start_before(d, d.view.cursor)
	if prefix_len < AUTO_COMPLETE_MIN_PREFIX && !_at_trigger(c, d, prefix_len) do return
	_request_completion(c, d, auto = true)
}

// _request_completion asks the server, or takes the words of the buffer.
@(private)
_request_completion :: proc(c: ^Client, d: ^editor.Document, auto: bool) {
	if s, _ := _asked_about(c, .Completion, quiet = true); s != nil do _ask_at_cursor(c, .Completion, auto)
	else do _complete_from_buffer(c, d, auto)
}

@(private)
_complete_step :: proc(c: ^Client, delta: int) {
	if c.e.options.auto_complete == .Off do return
	d := c.e.current
	if d == nil do return
	editor.cancel_timer(c.e, AUTO_COMPLETE_TIMER)
	if c.completion.doc == d && c.completion.version == d.version && d.view.cursor == c.completion.end {
		n := len(c.completion.items)
		if c.completion.preview && c.e.popup.active && n > 0 {
			c.completion.index = ((c.completion.index + delta) % n + n) % n
			editor.popup_move(c.e, delta)
			return
		}
		if !c.completion.preview && n > 1 {
			c.completion.index = ((c.completion.index + delta) % n + n) % n
			item := c.completion.items[c.completion.index].text
			c.completion.version = d.version + 1
			_type_over(c, c.completion.start, c.completion.end, item)
			c.completion.end = c.completion.start + len(item)
			c.completion.version = d.version
			_show_choices(c)
			editor.say(c.e, "Completion %d/%d: %s", c.completion.index + 1, n, item)
			return
		}
	}
	if !_complete_from_source(c, d) do _request_completion(c, d, auto = false)
}

// _completion_changed drops the choices when d changed in another way than by
// typing on.
@(private)
_completion_changed :: proc(c: ^Client, d: ^editor.Document) {
	if c.completion.doc != d || d.version == c.completion.version do return
	still_extending := c.completion.preview &&
		c.e.mode == editor.INSERT &&
		c.e.options.auto_complete == .Auto &&
		d.view.cursor > c.completion.end &&
		_word_start_before(d, d.view.cursor) == c.completion.start
	if !still_extending do _clear_completion(c)
}

@(private)
_handle_completion :: proc(s: ^Server, asked: Pending, result: json.Value) {
	c, d := s.client, s.client.e.current
	if d.id != asked.id || d.version != asked.version || d.view.cursor != asked.cursor || c.e.mode != editor.INSERT do return
	if asked.auto && c.e.options.auto_complete != .Auto do return
	list, _ := result.(json.Array)
	if several, ok := result.(json.Object); ok do list, _ = several["items"].(json.Array)
	word_start := _word_start_before(d, asked.cursor)
	prefix_len := asked.cursor - word_start
	prefix := string(rope.read(d.text, word_start, make([]u8, prefix_len, context.temp_allocator)))
	_clear_completion(c)
	_offer_snippets(c, d, prefix)
	seen := make(map[string]struct{}, min(len(list), 64), context.temp_allocator)
	offered := 0
	for entry in list {
		obj, _ := entry.(json.Object)
		choice := _read_choice(s, d, obj, word_start)
		key := choice.body if choice.body != "" else choice.text
		if choice.text == "" || key in seen do continue
		if asked.auto && prefix_len > 0 && !_goes_on_from(choice, prefix) do continue
		seen[key] = {}
		append(&c.completion.items, Choice{text = strings.clone(choice.text), body = strings.clone(choice.body)})
		offered += 1
	}
	if offered == 0 {
		if !asked.auto || prefix_len >= AUTO_COMPLETE_MIN_PREFIX do _complete_from_buffer(c, d, asked.auto)
		else do _clear_completion(c)
		return
	}
	if asked.auto {
		_show_preview_completion(c, d, word_start, asked.cursor)
	} else {
		_apply_completion(c, d, word_start, asked.cursor)
	}
}

// _read_choice takes an item of the protocol. Its edit counts when it is about
// the word before the cursor; else it is its text that does.
@(private)
_read_choice :: proc(s: ^Server, d: ^editor.Document, item: json.Object, word_start: int) -> Choice {
	SNIPPET :: 2 // the insertTextFormat
	label, _ := item["label"].(json.String)
	text, _ := item["insertText"].(json.String)
	edit, _ := item["textEdit"].(json.Object)
	range, given := edit["range"]
	if !given do range = edit["insert"] // an InsertReplaceEdit
	if first, _, ok := _parse_range(range); ok && _offset(d.text, first.line, first.column, s.encoding) == word_start {
		if new, has := edit["newText"].(json.String); has do text = new
	}
	if text == "" do text = label
	if _json_int(item["insertTextFormat"]) != SNIPPET || strings.index_any(text, "$\\}") < 0 do return {text = text}
	name, _ := item["filterText"].(json.String)
	if name == "" do name = strings.trim_space(label)
	return {text = name, body = text}
}

// _goes_on_from tells whether choice is something else than prefix, which was
// typed, and begins with it.
@(private)
_goes_on_from :: proc(choice: Choice, prefix: string) -> bool {
	return strings.has_prefix(choice.text, prefix) && (choice.body != "" || len(choice.text) > len(prefix))
}

@(private)
_free_choice :: proc(choice: Choice) {
	delete(choice.text)
	delete(choice.body)
	delete(choice.note)
}

// _complete_from_source offers what the source of d knows better than anybody
// else. They are few and at hand, so they are looked up again for every key.
@(private)
_complete_from_source :: proc(c: ^Client, d: ^editor.Document) -> bool {
	if d.source.offers == nil do return false
	start, offers := d.source.offers(d.source_state, d.text, d.draft, d.view.cursor)
	if len(offers) == 0 do return false
	_clear_completion(c)
	for offer in offers do append(&c.completion.items, Choice{text = strings.clone(offer.text), note = strings.clone(offer.note)})
	_show_preview_completion(c, d, start, d.view.cursor)
	c.e.popup.navigated = true // nothing else was meant, so Enter takes it
	return true
}

// _offer_snippets begins the choices with the person's own snippets.
@(private)
_offer_snippets :: proc(c: ^Client, d: ^editor.Document, prefix: string) {
	if prefix == "" do return
	for s in _snippets_of(c, d) do if strings.has_prefix(s.prefix, prefix) {
		append(&c.completion.items, Choice{text = strings.clone(s.prefix), body = strings.clone(s.body)})
	}
}

@(private)
_show_choices :: proc(c: ^Client) {
	x := &c.completion
	NOTE_COLUMN_MAX :: 24
	names := make([]string, len(x.items), context.temp_allocator)
	column := 0 // where the notes start
	for item in x.items do if item.note != "" do column = max(column, min(len(item.text), NOTE_COLUMN_MAX))
	for item, i in x.items {
		switch {
		case item.note != "": names[i] = fmt.tprintf("%-*s  %s", column, item.text, item.note)
		case item.body != "": names[i] = strings.concatenate({item.text, SNIPPET_MARK}, context.temp_allocator)
		case: names[i] = item.text
		}
	}
	editor.popup_show(c.e, .Cursor, names, x.index, 8, preview = x.preview, navigated = !x.preview)
}

@(private)
_word_start_before :: proc(d: ^editor.Document, cursor: int) -> int {
	line_start := rope.line_start(d.text, rope.line_of(d.text, cursor))
	if cursor <= line_start do return cursor
	MAX_WORD_LOOKBACK :: 256
	from := max(line_start, cursor - MAX_WORD_LOOKBACK)
	buf: [MAX_WORD_LOOKBACK]u8
	got := rope.read(d.text, from, buf[:cursor - from])
	i := len(got)
	for i > 0 && _is_word_byte(got[i - 1]) do i -= 1
	return from + i
}

@(private)
_show_preview_completion :: proc(c: ^Client, d: ^editor.Document, word_start, cursor: int) {
	c.completion.doc = d
	c.completion.version = d.version
	c.completion.start = word_start
	c.completion.end = cursor
	c.completion.index = 0
	c.completion.preview = true
	_show_choices(c)
}

@(private)
_apply_completion :: proc(c: ^Client, d: ^editor.Document, word_start, cursor: int) {
	if len(c.completion.items) == 1 && c.completion.items[0].body != "" {
		_put_snippet(c, word_start, cursor, c.completion.items[0].body) // there is nothing to choose
		return
	}
	first := c.completion.items[0].text
	c.completion.doc = d
	c.completion.version = d.version + 1
	_type_over(c, word_start, cursor, first)
	c.completion.version = d.version
	c.completion.start = word_start
	c.completion.end = word_start + len(first)
	c.completion.index = 0
	c.completion.preview = false
	if len(c.completion.items) > 1 {
		_show_choices(c)
		editor.say(c.e, "Completion 1/%d: %s (Ctrl-n/p)", len(c.completion.items), first)
	} else {
		editor.popup_close(c.e)
		editor.say(c.e, "Completed: %s", first)
	}
}

@(private)
_complete_from_buffer :: proc(c: ^Client, d: ^editor.Document, auto: bool) {
	cursor := d.view.cursor
	word_start := _word_start_before(d, cursor)
	prefix_len := cursor - word_start
	if prefix_len == 0 {
		if !auto do editor.say(c.e, "No completions")
		else do _clear_completion(c)
		return
	}
	pbuf := make([]u8, prefix_len, context.temp_allocator)
	prefix := string(rope.read(d.text, word_start, pbuf))

	window := AUTO_SCAN_WINDOW if auto else BUFFER_SCAN_WINDOW
	total := rope.length(d.text)
	lo := max(cursor - window, 0)
	hi := min(cursor + window, total)
	wbuf := make([]u8, hi - lo, context.temp_allocator)
	rope.read(d.text, lo, wbuf)

	seen := make(map[string]struct{}, 64, context.temp_allocator)
	found := make([dynamic]string, context.temp_allocator)
	i := 0
	for i < len(wbuf) {
		if !_is_word_byte(wbuf[i]) {
			i += 1
			continue
		}
		j := i + 1
		for j < len(wbuf) && _is_word_byte(wbuf[j]) do j += 1
		word := string(wbuf[i:j])
		if len(word) > prefix_len && strings.has_prefix(word, prefix) && !(lo + i == word_start && lo + j == cursor) {
			if word not_in seen {
				seen[word] = {}
				append(&found, word)
			}
		}
		i = j
	}
	slice.sort(found[:])
	_clear_completion(c)
	_offer_snippets(c, d, prefix)
	for w in found do append(&c.completion.items, Choice{text = strings.clone(w)})
	if len(c.completion.items) == 0 {
		if !auto do editor.say(c.e, "No completions")
		return
	}
	if auto {
		_show_preview_completion(c, d, word_start, cursor)
	} else {
		_apply_completion(c, d, word_start, cursor)
	}
}

@(private)
_clear_completion :: proc(c: ^Client) {
	for item in c.completion.items do _free_choice(item)
	clear(&c.completion.items)
	c.completion.doc = nil
	c.completion.preview = false
	editor.popup_close(c.e)
}

@(private)
_is_word_byte :: proc(b: u8) -> bool {
	return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || (b >= '0' && b <= '9') || b == '_'
}
