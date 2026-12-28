package editor

// Which keys do what. Features say so here instead of catching keys: whoever
// owns the keyboard looks sequences up, and anybody can list them.

import "core:fmt"
import "tzt:keys"

// The modes keys are registered for, as Editor.mode names them, and as `map`
// lines in the config file do.
NORMAL :: "NORMAL"
INSERT :: "INSERT"
VISUAL :: "VISUAL"
VISUAL_LINE :: "V-LINE"
VISUAL_BLOCK :: "V-BLOCK"
// OPERATOR is never in Editor.mode: it is NORMAL while an operator waits for
// what it is to work on.
OPERATOR :: "OPERATOR"

// COMMAND_MODES are those in which a letter is a command.
COMMAND_MODES := [?]string{NORMAL, VISUAL, VISUAL_LINE, VISUAL_BLOCK}

KEY_SEQUENCE_MAX :: 4

// COUNT in the arguments of a key becomes the number typed before it, or
// nothing when there was none.
COUNT :: "{count}"

Key_Kind :: enum {
	Command, // runs command with arguments
	Built_In, // means something to the owner of the keyboard, who knows it by id
	User, // a map of the person; arguments holds the keys it stands for
}

Key_Binding :: struct {
	mode:        string,
	sequence:    string, // the keys as registered, like "<C-w>v"
	command:     string,
	arguments:   string,
	description: string,
	kind:        Key_Kind,
	jump:        bool, // the place it is pressed at is one to come back to
	id:          int,
	strokes:     [KEY_SEQUENCE_MAX]keys.Stroke,
	count:       int, // of strokes
	next:        int, // in Keymap.bindings, of those that start alike; -1: none
}

// Keymap holds the bindings in the order they were added; list them all with
// a loop over e.keymap.bindings.
Keymap :: struct {
	bindings: [dynamic]Key_Binding,
	first:    [64]int, // by _slot, one more than the index; 0: none
}

// add_key makes keys run command, which must exist, in mode. All strings are
// kept as they are, not copied: use constants. Keys that are taken, or that
// begin or continue others in the same mode, are a mistake in the program and
// stop it. So does a printable character first in INSERT mode, which could not
// be typed any more, and a key without a description.
add_key :: proc(e: ^Editor, mode, keys, command, arguments, description: string, jump := false) {
	fmt.assertf(command in e.commands, "editor: %s %s: there is no command %q", mode, keys, command)
	_bind(e, {mode = mode, sequence = keys, command = command, arguments = arguments, description = description, jump = jump})
}

// Keys is a table of keys, like Commands.
Keys :: []struct {
	keys, command, arguments, description: string,
	jump: bool,
}

// add_keys adds a table of keys to each of modes, as add_key does.
add_keys :: proc(e: ^Editor, modes: []string, table: Keys) {
	for mode in modes do for key in table {
		add_key(e, mode, key.keys, key.command, key.arguments, key.description, key.jump)
	}
}

// add_built_in lists a key that the owner of the keyboard handles itself.
// find_key returns it with id.
add_built_in :: proc(e: ^Editor, mode, keys: string, id: int, description: string) {
	_bind(e, {mode = mode, sequence = keys, id = id, description = description, kind = .Built_In})
}

// add_user_key lists a map of the person. It is only for show: whoever applies
// the maps does so before keys are looked up, so they may hide other keys.
add_user_key :: proc(e: ^Editor, mode, keys, to: string) {
	append(&e.keymap.bindings, Key_Binding{mode = mode, sequence = keys, arguments = to, kind = .User, next = -1})
}

// find_key returns what typed means in mode, nil if nothing. more: it is the
// beginning of longer keys. The binding is valid until another is added.
find_key :: proc(e: ^Editor, mode: string, typed: []keys.Stroke) -> (binding: ^Key_Binding, more: bool) {
	if len(typed) == 0 do return
	for i := e.keymap.first[_slot(typed[0])] - 1; i >= 0; {
		b := &e.keymap.bindings[i]
		i = b.next
		if b.mode != mode || b.count < len(typed) || !_starts_alike(b.strokes[:], typed) do continue
		if b.count == len(typed) do return b, false
		more = true
	}
	return nil, more
}

@(private)
_bind :: proc(e: ^Editor, binding: Key_Binding) {
	b := binding
	fmt.assertf(b.description != "", "editor: %s %s has no description", b.mode, b.sequence)
	for rest := b.sequence; rest != ""; {
		stroke, size, ok := keys.read_stroke(rest)
		fmt.assertf(ok && b.count < KEY_SEQUENCE_MAX, "editor: %s %s cannot be read", b.mode, b.sequence)
		b.strokes[b.count] = stroke
		b.count += 1
		rest = rest[size:]
	}
	fmt.assertf(b.count > 0, "editor: no keys for %s", b.description)
	typed := b.strokes[0].name == .Char && b.strokes[0].mods == {}
	fmt.assertf(b.mode != INSERT || !typed, "editor: %s %s could not be typed any more", b.mode, b.sequence)

	slot := &e.keymap.first[_slot(b.strokes[0])]
	for i := slot^ - 1; i >= 0; i = e.keymap.bindings[i].next {
		other := &e.keymap.bindings[i]
		same := min(b.count, other.count)
		taken := b.mode == other.mode && _starts_alike(b.strokes[:], other.strokes[:same])
		fmt.assertf(!taken, "editor: %s %s (%s) is in the way of %s (%s)", b.mode, b.sequence, b.description, other.sequence, other.description)
	}
	b.next = slot^ - 1
	append(&e.keymap.bindings, b)
	slot^ = len(e.keymap.bindings)
}

@(private)
_starts_alike :: proc(strokes, start: []keys.Stroke) -> bool {
	for stroke, i in start do if strokes[i] != stroke do return false
	return true
}

@(private)
_slot :: proc(stroke: keys.Stroke) -> int {
	return (int(stroke.char) ~ int(stroke.name) * 7 ~ int(transmute(u8)stroke.mods) * 13) & 63
}
