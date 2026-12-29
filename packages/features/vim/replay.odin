package vim

// Keys pressed again: macros and the dot command.

import "core:strconv"
import "core:strings"
import "tzt:editor"
import "tzt:glyph"
import "tzt:keys"
import "tzt:layout"

@(private)
MACRO_DEPTH_MAX :: 16

// Recorded is a key as it was pressed.
@(private)
Recorded :: struct {
	using key: keys.Key, // its text is owned
	pair:      Pair,
	done:      Done, // its text is owned
}

// Done is what a key did that was about a completion. Pressed again it would
// find other choices or none, so it does this instead of what it means.
@(private)
Done :: struct {
	what: enum u8 {
		None, // it was an ordinary key
		Nothing, // it only chose
		Over, // words came over the last bytes before the cursor
		Snippet, // the snippet words did
	},
	over:  int, // how many bytes
	words: string,
}

@(private)
_is_replaying :: proc(v: ^Vim) -> bool {
	return v.repeating || v.macro_depth > 0
}

@(private)
_recorded :: proc(key: keys.Key, pair: Pair, done: Done) -> Recorded {
	recorded := Recorded{key, pair, done}
	recorded.text = strings.clone(key.text)
	recorded.done.words = strings.clone(done.words)
	return recorded
}

@(private)
_forget_key :: proc(key: Recorded) {
	delete(key.text)
	delete(key.done.words)
}

@(private)
_forget_keys :: proc(list: ^[dynamic]Recorded) {
	for key in list do _forget_key(key)
	clear(list)
}

// _note_done keeps what the key being pressed did or, when the answer of a
// server does it later, the last one.
@(private)
_note_done :: proc(v: ^Vim, done: Done) {
	if _is_replaying(v) do return
	if v.pressing {
		v.done = _joined(v.done, done) or_else done
		v.done.words = strings.clone(v.done.words, context.temp_allocator)
		return
	}
	v.changed = true
	_note_late(&v.recording, done)
	if v.macro_reg != 0 do _note_late(&v.macro_buf, done)
}

// _joined makes one of what a key did in two steps. It is not ok when both
// have to stay.
@(private)
_joined :: proc(before, done: Done) -> (both: Done, ok: bool) {
	if before.what == .Nothing do return done, true
	// The word goes first, then its snippet comes.
	if before.what == .Over && before.words == "" && done.what == .Snippet do return {.Snippet, before.over, done.words}, true
	return {}, false
}

@(private)
_note_late :: proc(list: ^[dynamic]Recorded, done: Done) {
	if len(list) > 0 {
		last := list[len(list) - 1]
		if both, ok := _joined(last.done, done); ok {
			list[len(list) - 1] = _recorded(last.key, last.pair, both)
			_forget_key(last)
			return
		}
	}
	append(list, _recorded({}, .None, done))
}

// _do_again does what v.done says.
@(private)
_do_again :: proc(e: ^editor.Editor, v: ^Vim) {
	_cancel_completion(e)
	v.snippet.fresh = false
	if v.done.what == .Nothing do return
	t := text_of(e)
	at := e.current.view.cursor
	start := max(at - v.done.over, layout.text_start(t.flow, line_of(&t, at)))
	if start < at do start = glyph.floor(t.flow.text, start)
	words := v.done.words if v.done.what == .Over else ""
	_snippet_type(e, v, {start, at, words, len(words)})
	if v.done.what == .Snippet do _cmd_snippet_insert(e, v, v.done.words, false)
}

// _cmd_type_over is how a completion types, so that . and macros know of it.
@(private)
_cmd_type_over :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	v := (^Vim)(data)
	number, _, words := strings.partition(arguments, " ")
	over, ok := strconv.parse_int(number, 10)
	at := e.current.view.cursor
	if v.mode != .Insert || !ok || over < 0 || over > at {
		editor.fail(e, "type-over works while typing, and needs how many bytes before the cursor to replace")
		return
	}
	_note_done(v, {.Over, over, words})
	_snippet_type(e, v, {at - over, at, words, len(words)})
	if !v.pressing do _see(e, v)
}

@(private)
_play_macro :: proc(e: ^editor.Editor, v: ^Vim, reg: u8, count: int) {
	if v.macro_depth >= MACRO_DEPTH_MAX {
		editor.fail(e, "Macro recursion depth exceeded (%d)", MACRO_DEPTH_MAX)
		v.macro_aborted = true
		return
	}
	idx := reg - 'a'
	if len(v.macros[idx]) == 0 do return

	snap := make([]Recorded, len(v.macros[idx]))
	for k, i in v.macros[idx] do snap[i] = _recorded(k.key, k.pair, k.done)
	defer {
		for k in snap do _forget_key(k)
		delete(snap)
	}

	if v.macro_depth == 0 do v.macro_aborted = false
	v.macro_depth += 1
	defer {
		v.macro_depth -= 1
		if v.macro_depth == 0 do v.macro_aborted = false
		v.pair, v.done = .None, {}
	}

	_forget_keys(&v.recording)
	v.changed = false
	refusals := e.refusals
	for _ in 0 ..< min(count, 10_000) {
		for k in snap {
			v.pair, v.done = k.pair, k.done
			// Its Escape is not the person's wish to give up a wait, and its
			// keys go before those typed since.
			if e.hold.active do editor.hold_mapped(e, k.key)
			else do editor.press(e, k.key)
			if v.macro_aborted || e.quit || e.refusals != refusals do return
		}
	}
}

// _repeat presses the keys of the last change again.
@(private)
_repeat :: proc(e: ^editor.Editor, v: ^Vim) {
	_reset(v)
	_forget_keys(&v.recording)
	if v.repeating do return
	v.repeating = true
	refusals := e.refusals
	for key in v.repeatable {
		v.pair, v.done = key.pair, key.done
		press(e, v, key.key)
		_settle(e, v)
		if e.refusals == refusals do continue
		if !_idle(v) do _escape(e, v) // its own Escape does not come any more
		break
	}
	v.repeating = false
	v.changed = false
	v.pair, v.done = .None, {}
}
