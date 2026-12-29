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
	keys:   [dynamic]Held_Key,
	front:  int, // how many of keys came from hold_mapped during this wait
	stop:   proc(data: rawptr), // called when the wait is given up, if not nil
	data:   rawptr,
}

Held_Key :: struct {
	using key: keys.Key,
	mapped:    bool, // it is what a map stands for, and goes through no map again
}

// hold starts a wait and returns its ticket. cancel must stay valid until
// the result comes in, and so must data when there is a stop: that is for
// waits that do not look at cancel, such as one for another program.
hold :: proc(e: ^Editor, cancel: ^bool, stop: proc(data: rawptr) = nil, data: rawptr = nil) -> u64 {
	assert(!e.hold.active, "editor: already waiting")
	e.hold.active = true
	e.hold.ticket += 1
	e.hold.cancel = cancel
	e.hold.front = 0
	e.hold.stop, e.hold.data = stop, data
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
		if e.hold.stop != nil do e.hold.stop(e.hold.data)
		_drop_held(e)
		say(e, "Cancelled")
		return
	}
	held := Held_Key{key = key}
	held.text = strings.clone(key.text)
	append(&e.hold.keys, held)
}

// hold_mapped holds back a key that a map stands for, while the editor waits.
// The keys of one map stay together, before those that were typed after it.
// Released, it reaches Keyboard.press with e.mapped set.
hold_mapped :: proc(e: ^Editor, key: keys.Key) {
	assert(e.hold.active, "editor: nothing to wait for")
	held := Held_Key{key = key, mapped = true}
	held.text = strings.clone(key.text)
	inject_at(&e.hold.keys, e.hold.front, held)
	e.hold.front += 1
}

@(private)
_release_held :: proc(e: ^Editor) {
	for len(e.hold.keys) > 0 && !e.hold.active {
		held := e.hold.keys[0]
		ordered_remove(&e.hold.keys, 0)
		e.mapped = held.mapped
		_route(e, held.key)
		e.mapped = false
		_settle(e)
		delete(held.text)
	}
}

// _drop_mapped drops what is left of the map or macro that comes next. The
// keys that were typed after it stay.
@(private)
_drop_mapped :: proc(e: ^Editor) {
	count := 0
	for count < len(e.hold.keys) && e.hold.keys[count].mapped {
		delete(e.hold.keys[count].text)
		count += 1
	}
	remove_range(&e.hold.keys, 0, count)
	e.hold.front = 0
}

@(private)
_drop_held :: proc(e: ^Editor) {
	for key in e.hold.keys do delete(key.text)
	clear(&e.hold.keys)
}
