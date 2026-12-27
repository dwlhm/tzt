package buffer

// A text that changes only through apply, undo and redo. Texts are
// persistent, so the history is the earlier texts themselves.

import "tzt:rope"

Buffer :: struct {
	pool:       ^rope.Pool,
	text:       ^rope.Node,
	version:    u64, // counts every change; an edit names the one it was made for
	state:      u64, // names this content; undo brings an earlier one back
	last_state: u64,
	undo, redo: [dynamic]Moment,
	group:      Group,
}

// Edit replaces the bytes [start, end) with text (borrowed, nil: nothing).
Edit :: struct {
	start, end: int,
	text:       ^rope.Node,
}

Error :: enum {
	None,
	Stale, // made for another version of the text
	Out_Of_Range,
	Overlap, // edits must be in order and apart
}

@(private)
Moment :: struct {
	text:  ^rope.Node,
	state: u64,
	at:    int, // where the change that left this moment starts
}

@(private)
Group :: enum {
	None,
	Open, // no change yet
	Changed, // later changes undo together with the first
}

// init takes ownership of text.
init :: proc(b: ^Buffer, pool: ^rope.Pool, text: ^rope.Node) {
	b^ = {pool = pool, text = text}
}

destroy :: proc(b: ^Buffer) {
	rope.release(b.pool, b.text)
	_forget(b, &b.undo)
	_forget(b, &b.redo)
	delete(b.undo)
	delete(b.redo)
}

// apply makes all edits at once, or none. Offsets refer to the text of
// version base.
apply :: proc(b: ^Buffer, base: u64, edits: []Edit) -> Error {
	if base != b.version do return .Stale
	reached := 0
	for e, i in edits {
		if e.start < 0 || e.end < e.start || e.end > rope.length(b.text) do return .Out_Of_Range
		if i > 0 && e.start < reached do return .Overlap
		reached = e.end
	}
	if len(edits) == 0 do return .None

	text := rope.retain(b.text)
	#reverse for e in edits {
		next := rope.splice(b.pool, text, e.start, e.end, e.text)
		rope.release(b.pool, text)
		text = next
	}
	if b.group == .Changed {
		rope.release(b.pool, b.text)
	} else {
		append(&b.undo, Moment{b.text, b.state, edits[0].start})
		if b.group == .Open do b.group = .Changed
	}
	_forget(b, &b.redo)
	b.last_state += 1
	b.text, b.state = text, b.last_state
	b.version += 1
	return .None
}

// group_begin makes every change until group_end one step of the history.
group_begin :: proc(b: ^Buffer) {
	if b.group == .None do b.group = .Open
}

group_end :: proc(b: ^Buffer) {
	b.group = .None
}

// undo goes back one step and returns where the change was.
undo :: proc(b: ^Buffer) -> (at: int, ok: bool) {
	return _step(b, &b.undo, &b.redo)
}

redo :: proc(b: ^Buffer) -> (at: int, ok: bool) {
	return _step(b, &b.redo, &b.undo)
}

Undo_Entry :: struct {
	text: ^rope.Node,
	at:   int,
}

undo_len :: proc(b: ^Buffer) -> int {
	return len(b.undo)
}

undo_entry :: proc(b: ^Buffer, index: int) -> Undo_Entry {
	m := b.undo[index]
	return {m.text, m.at}
}

// restore_undo replaces an empty undo stack with earlier snapshots (taking
// ownership of each entry's rope node).
restore_undo :: proc(b: ^Buffer, entries: []Undo_Entry) {
	if len(b.undo) > 0 || len(b.redo) > 0 {
		for e in entries do rope.release(b.pool, e.text)
		return
	}
	for e in entries {
		b.last_state += 1
		append(&b.undo, Moment{e.text, b.last_state, e.at})
	}
	b.last_state += 1
	b.state = b.last_state
}

@(private)
_step :: proc(b: ^Buffer, from, to: ^[dynamic]Moment) -> (at: int, ok: bool) {
	moment := pop_safe(from) or_return
	group_end(b)
	append(to, Moment{b.text, b.state, moment.at})
	b.text, b.state = moment.text, moment.state
	b.version += 1
	return min(moment.at, rope.length(b.text)), true
}

@(private)
_forget :: proc(b: ^Buffer, moments: ^[dynamic]Moment) {
	for m in moments do rope.release(b.pool, m.text)
	clear(moments)
}
