package vim

// Snippets while they are filled in: Tab goes from place to place, and what is
// typed at one of them shows up wherever its number stands. snippet_text.odin
// reads the grammar.

import "core:strings"
import "tzt:buffer"
import "tzt:editor"
import "tzt:keys"
import "tzt:rope"

// SNIPPET_MAX is the longest snippet, in bytes.
@(private)
SNIPPET_MAX :: 64 * 1024

// COMPLETED_BEFORE is how far before the cursor a completion may reach.
@(private)
COMPLETED_BEFORE :: 256

// Stop is a place in the document. They are in the order of the text, one
// that holds others before those.
@(private)
Stop :: struct {
	number:     int,
	start, end: int,
	parent:     int, // the stop it is in, -1: none
	mirror:     bool, // it shows what the main stop of its number has
	gone:       bool,
	choices:    []string, // owned
}

@(private)
Snippet :: struct {
	active:   bool,
	stops:    [dynamic]Stop,
	at:       int, // the index of the stop the person is at
	fresh:    bool, // it still has its default, which typing replaces
	choosing: bool, // its choices are on the screen
	choice:   int,
	// The document as it was after the last key.
	document: u64,
	version:  u64,
	text:     ^rope.Node, // retained
	cursor:   int,
}

@(private)
_cmd_snippet_insert :: proc(e: ^editor.Editor, data: rawptr, body: string, _: bool) {
	v := (^Vim)(data)
	if v.mode != .Insert {
		editor.fail(e, "A snippet is inserted while typing")
		return
	}
	if len(body) > SNIPPET_MAX {
		editor.fail(e, "The snippet is too long (at most %d KiB)", SNIPPET_MAX >> 10)
		return
	}
	_note_done(v, {.Snippet, 0, body})
	_snippet_end(e, v)
	t := text_of(e)
	at := e.current.view.cursor
	text, stops := snippet_text(e, &t, at, body)
	if !_apply_typing(e, {_typed(&t, at, at, text)}) do return
	s := &v.snippet
	for &stop in stops {
		stop.start += at
		stop.end += at
		stop.choices = _clone_choices(stop.choices)
		append(&s.stops, stop)
	}
	s.active, s.at = true, -1
	_snippet_sync(e, s)
	_snippet_go(e, v, 1)
	if !v.pressing do _see(e, v)
}

@(private)
_clone_choices :: proc(choices: []string) -> []string {
	if len(choices) == 0 do return nil
	owned := make([]string, len(choices))
	for choice, i in choices do owned[i] = strings.clone(choice)
	return owned
}

@(private)
_snippet_end :: proc(e: ^editor.Editor, v: ^Vim) {
	s := &v.snippet
	if !s.active do return
	if s.choosing do editor.popup_close(e)
	_snippet_forget(v)
}

@(private)
_snippet_forget :: proc(v: ^Vim) {
	s := &v.snippet
	for stop in s.stops {
		for choice in stop.choices do delete(choice)
		delete(stop.choices)
	}
	clear(&s.stops)
	rope.release(v.pool, s.text)
	s.text = nil
	s.active, s.fresh, s.choosing = false, false, false
}

@(private)
_snippet_sync :: proc(e: ^editor.Editor, s: ^Snippet) {
	d := e.current
	if s.text != d.text {
		rope.release(&e.pool, s.text)
		s.text = rope.retain(d.text)
	}
	s.document, s.version, s.cursor = d.id, d.version, d.view.cursor
}

// _snippet_check ends the session when something else changed the text, or
// brought another one into view.
@(private)
_snippet_check :: proc(e: ^editor.Editor, v: ^Vim) {
	s := &v.snippet
	if s.active && (e.current.id != s.document || e.current.version != s.version) do _snippet_end(e, v)
}

// _snippet_go goes on to the next stop, or back. Behind the last one, and at
// $0 when it is empty, the snippet is done.
@(private)
_snippet_go :: proc(e: ^editor.Editor, v: ^Vim, way: int) {
	s := &v.snippet
	last :: proc(number: int) -> int {return max(int) if number == 0 else number} // $0 comes last
	here := last(s.stops[s.at].number) if s.at >= 0 else 0
	next := -1
	for stop, i in s.stops {
		if stop.mirror || stop.gone || (last(stop.number) - here) * way <= 0 do continue
		if next < 0 || (last(stop.number) - last(s.stops[next].number)) * way < 0 do next = i
	}
	if next < 0 && way < 0 do return
	if s.choosing do editor.popup_close(e)
	s.choosing, s.fresh = false, false
	_cancel_completion(e)
	if next < 0 {
		editor.move(e.current, s.stops[s.at].end)
		_snippet_end(e, v)
		return
	}
	stop := s.stops[next]
	s.at = next
	editor.move(e.current, stop.end)
	s.cursor = stop.end
	s.fresh = stop.end > stop.start
	if stop.number == 0 && !s.fresh {
		_snippet_end(e, v)
		return
	}
	if len(stop.choices) < 2 do return
	s.choosing, s.choice = true, 0
	editor.popup_show(e, .Cursor, stop.choices, 0, 8, navigated = true)
}

// _snippet_key does what a key means for the snippet only, and reports whether
// that was all of it.
@(private)
_snippet_key :: proc(e: ^editor.Editor, v: ^Vim, key: keys.Key, act: Act, typed: bool) -> bool {
	s := &v.snippet
	stop := s.stops[s.at]
	if s.choosing && e.popup.active {
		way := 0
		switch {
		case key.name == .Down, key.char == 'n' && key.mods == {.Ctrl}:
			way = 1
		case key.name == .Up, key.char == 'p' && key.mods == {.Ctrl}:
			way = -1
		case key.name == .Enter:
			editor.popup_close(e)
			s.choosing, s.fresh = false, false
			return true
		}
		if way != 0 {
			s.choice = (s.choice + way + len(stop.choices)) % len(stop.choices)
			editor.popup_move(e, way)
			text := stop.choices[s.choice]
			_snippet_type(e, v, {stop.start, stop.end, text, len(text)})
			s.fresh = s.active
			return true
		}
		if key.name != .Tab {
			editor.popup_close(e)
			s.choosing = false
		}
	} else if e.popup.active {
		if key.name == .Tab || key.name == .Down || key.name == .Up do return false // of the completion
	}
	if key.name == .Tab && (key.mods == {} || key.mods == {.Shift}) {
		_snippet_go(e, v, 1 if key.mods == {} else -1)
		return true
	}
	if !s.fresh do return false
	s.fresh = false
	#partial switch act {
	case .Erase, .Erase_After, .Erase_Word, .Erase_Line:
		_snippet_type(e, v, {start = stop.start, end = stop.end})
		return true
	case .None, .New_Line:
		if typed || key.name == .Paste || act == .New_Line do _snippet_type(e, v, {start = stop.start, end = stop.end})
	}
	return false
}

// _snippet_type types and lets the snippet follow.
@(private)
_snippet_type :: proc(e: ^editor.Editor, v: ^Vim, typing: Typing) {
	if _apply_typing(e, {typing}) && v.snippet.active do _snippet_edited(e, v, typing.start, typing.end, len(typing.text))
}

// _snippet_follow is called after every key of Insert mode. When a command
// typed, such as a completion that was taken, it typed right before the cursor.
@(private)
_snippet_follow :: proc(e: ^editor.Editor, v: ^Vim) {
	s := &v.snippet
	if !s.active do return
	d := e.current
	if d.id == s.document && d.version == s.version {
		s.cursor = d.view.cursor
		return
	}
	stop := s.stops[s.at]
	grown := rope.length(d.text) - rope.length(s.text)
	cursor := d.view.cursor
	from := max(stop.start - COMPLETED_BEFORE, 0)
	inside := d.id == s.document && cursor - s.cursor == grown && s.cursor >= stop.start && s.cursor <= stop.end && cursor >= stop.start
	if !inside || !_same_text(s.text, d.text, from, stop.start) {
		_snippet_end(e, v)
		return
	}
	_snippet_edited(e, v, stop.start, s.cursor, cursor - stop.start)
}

@(private)
_same_text :: proc(a, b: ^rope.Node, start, end: int) -> bool {
	buf: [2][COMPLETED_BEFORE]u8
	return string(rope.read(a, start, buf[0][:end - start])) == string(rope.read(b, start, buf[1][:end - start]))
}

// _snippet_edited takes note that size bytes came in place of [start, end) in
// the current stop, and types the same into the mirrors. An edit anywhere else
// ends the snippet.
@(private)
_snippet_edited :: proc(e: ^editor.Editor, v: ^Vim, start, end, size: int) {
	s := &v.snippet
	stop := s.stops[s.at]
	if start < stop.start || end > stop.end {
		_snippet_end(e, v)
		return
	}
	_shift_stops(s.stops[:], s.at, start, end, size)
	// What is in a stop is in those around it, too.
	for i := s.at; i >= 0; i = s.stops[i].parent do _fill_mirrors(e, s, i)
	_snippet_sync(e, s)
}

// _is_inside tells whether the stop i is in the stop outer.
@(private)
_is_inside :: proc(stops: []Stop, i, outer: int) -> bool {
	for at := stops[i].parent; at >= 0; at = stops[at].parent do if at == outer do return true
	return false
}

// _shift_stops moves the stops after size bytes came in place of [start, end)
// in the stop at.
@(private)
_shift_stops :: proc(stops: []Stop, at, start, end, size: int) {
	grown := size - (end - start)
	for &stop, i in stops {
		switch {
		case i == at, _is_inside(stops, at, i):
			stop.end += grown
		case _is_inside(stops, i, at):
			if stop.end <= start do continue
			if stop.start < end do stop = {number = stop.number, start = start, end = start, parent = stop.parent, choices = stop.choices, gone = true}
			else do stop.start, stop.end = stop.start + grown, stop.end + grown
		case i > at:
			stop.start, stop.end = stop.start + grown, stop.end + grown
		}
	}
}

@(private)
_fill_mirrors :: proc(e: ^editor.Editor, s: ^Snippet, main: int) {
	d := e.current
	source := s.stops[main]
	if source.mirror do return
	size := source.end - source.start
	content := rope.slice(&e.pool, d.text, source.start, source.end)
	defer rope.release(&e.pool, content)
	edits := make([dynamic]buffer.Edit, context.temp_allocator)
	filled := make([dynamic]int, context.temp_allocator)
	cursor := d.view.cursor
	for stop, i in s.stops {
		if !stop.mirror || stop.gone || stop.number != source.number || _is_inside(s.stops[:], i, main) do continue
		append(&edits, buffer.Edit{stop.start, stop.end, content})
		append(&filled, i)
		if i < main do cursor += size - (stop.end - stop.start)
	}
	if len(edits) == 0 do return
	editor.change_all(e, edits[:], cursor)
	for i in filled do _shift_stops(s.stops[:], i, s.stops[i].start, s.stops[i].end, size)
}

// _snippet_selection returns the default that typing will replace.
@(private)
_snippet_selection :: proc(v: ^Vim) -> [2]int {
	s := &v.snippet
	if !s.active || !s.fresh do return {}
	return {s.stops[s.at].start, s.stops[s.at].end}
}

// _expand_word puts the snippet in that the word before the cursor stands for,
// if there is one, and reports whether there was.
@(private)
_expand_word :: proc(e: ^editor.Editor) -> bool {
	if "snippet-expand" not_in e.commands do return false
	d, version := e.current, e.current.version
	editor.run(e, "snippet-expand")
	return e.current != d || d.version != version
}
