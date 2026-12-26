package editor

// While the text a key would act on is still on its way (opening a document,
// a long search), keys are held back in order. Nothing else stops.

import "core:strings"
import "core:sync"
import "tzt:keys"

Hold :: struct {
	active: bool,
	ticket: u64, // names the wait, so a late result can be told apart
	cancel: ^bool, // set when the wait is given up
	keys:   [dynamic]keys.Key,
}

// hold starts a wait and returns its ticket. cancel must stay valid until
// the result comes in.
hold :: proc(e: ^Editor, cancel: ^bool) -> u64 {
	assert(!e.hold.active, "editor: already waiting")
	e.hold.active = true
	e.hold.ticket += 1
	e.hold.cancel = cancel
	return e.hold.ticket
}

// unhold ends the wait of ticket, and reports whether its result is still
// wanted.
unhold :: proc(e: ^Editor, ticket: u64) -> bool {
	if !e.hold.active || e.hold.ticket != ticket do return false
	e.hold.active = false
	return true
}

@(private)
_press_held :: proc(e: ^Editor, key: keys.Key) {
	if key.name == .Escape || key.char == 'c' && key.mods == {.Ctrl} {
		sync.atomic_store(e.hold.cancel, true)
		e.hold.active = false
		_drop_held(e)
		say(e, "Cancelled")
		return
	}
	held := key
	held.text = strings.clone(key.text)
	append(&e.hold.keys, held)
}

@(private)
_release_held :: proc(e: ^Editor) {
	done := 0
	for done < len(e.hold.keys) && !e.hold.active {
		key := e.hold.keys[done]
		done += 1
		_route(e, key)
		_settle(e)
		delete(key.text)
	}
	remove_range(&e.hold.keys, 0, done)
}

@(private)
_drop_held :: proc(e: ^Editor) {
	for key in e.hold.keys do delete(key.text)
	clear(&e.hold.keys)
}
