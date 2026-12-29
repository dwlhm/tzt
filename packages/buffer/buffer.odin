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
	tail:       ^rope.Node, // what extend added since there is a history
	changed:    Maybe(Change), // since the last take_change
	log:        [dynamic]Step, // for changes_since, oldest first
}

// Step is one entry of the log.
@(private)
Step :: struct {
	version:      u64, // the one it led to
	lines, bytes: Change,
	merged:       bool, // many steps: only where the first of them starts is known
}

// LOG_MAX is how many steps are told apart. Older ones become one, so somebody
// who asks late is told that more changed than did, never less.
@(private)
LOG_MAX :: 512

// UNKNOWN is the old_end of a change that may reach to the end of the text.
UNKNOWN :: max(int)

// Change tells where two versions of a text differ: the lines [first, old_end)
// of the earlier one became the lines [first, new_end) of the later one. All
// other lines are the same.
Change :: struct {
	first, old_end, new_end: int,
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
	text:   ^rope.Node, // without what extend added later
	state:  u64,
	at:     int, // where the change that left this moment starts
	change: Change, // that change
	bytes:  Change, // the same, counted in bytes
	tail:   int, // how much of the buffer's tail is in text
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
	rope.release(b.pool, b.tail)
	_forget(b, &b.undo)
	_forget(b, &b.redo)
	delete(b.undo)
	delete(b.redo)
	delete(b.log)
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
	old_end := edits[len(edits) - 1].end
	bytes := Change{edits[0].start, old_end, old_end + rope.length(text) - rope.length(b.text)}
	change := _change(b.text, text, bytes)
	if b.group == .Changed {
		rope.release(b.pool, b.text)
		first := &b.undo[len(b.undo) - 1]
		first.change = _compose(first.change, change)
		first.bytes = _compose(first.bytes, bytes)
	} else {
		append(&b.undo, Moment{b.text, b.state, edits[0].start, change, bytes, rope.length(b.tail)})
		if b.group == .Open do b.group = .Changed
	}
	_forget(b, &b.redo)
	b.last_state += 1
	b.text, b.state = text, b.last_state
	b.version += 1
	_note(b, change, bytes)
	return .None
}

// extend adds text (borrowed) at the end as if it had always been there: it is
// no step of the history, state stays, and undo and redo keep it.
extend :: proc(b: ^Buffer, text: ^rope.Node) {
	if text == nil do return
	_lengthen(b, rope.length(b.text), text, _appended(b.pool, b.text, text))
	if len(b.undo) == 0 && len(b.redo) == 0 do return
	tail := _appended(b.pool, b.tail, text)
	rope.release(b.pool, b.tail)
	b.tail = tail
}

// _lengthen takes longer (owned), which is the text with added at at.
@(private)
_lengthen :: proc(b: ^Buffer, at: int, added, longer: ^rope.Node) {
	bytes := Change{at, at, at + rope.length(added)}
	change := _change(b.text, longer, bytes)
	rope.release(b.pool, b.text)
	b.text = longer
	b.version += 1
	_note(b, change, bytes)
}

// extend_at is extend at another place than the end. A step that changed what is
// before at, and those older than it, have no such place and are forgotten.
extend_at :: proc(b: ^Buffer, at: int, text: ^rope.Node) {
	if text == nil do return
	if at == rope.length(b.text) {
		extend(b, text)
		return
	}
	_lengthen(b, at, text, rope.splice(b.pool, b.text, at, at, text))
	_extend_moments(b, &b.undo, at, text)
	_extend_moments(b, &b.redo, at, text)
	if len(b.undo) == 0 && b.group == .Changed do b.group = .Open
}

@(private)
_extend_moments :: proc(b: ^Buffer, moments: ^[dynamic]Moment, at: int, text: ^rope.Node) {
	size := rope.length(text)
	// What the change of the moment led to. A moment has no text of the tail that
	// came after it, so that is added to compare the two.
	next := rope.retain(b.text)
	defer rope.release(b.pool, next)
	#reverse for &m, i in moments {
		if m.bytes.first < at || rope.length(m.text) < at {
			for old in moments[:i + 1] do rope.release(b.pool, old.text)
			remove_range(moments, 0, i + 1)
			return
		}
		longer := rope.splice(b.pool, m.text, at, at, text)
		rope.release(b.pool, m.text)
		m.text = longer
		m.at += size
		m.bytes = {m.bytes.first + size, m.bytes.old_end + size, m.bytes.new_end + size}
		since := rope.slice(b.pool, b.tail, m.tail, rope.length(b.tail))
		whole := _appended(b.pool, m.text, since)
		rope.release(b.pool, since)
		m.change = _change(whole, next, m.bytes)
		rope.release(b.pool, next)
		next = whole
	}
}

// take_change returns what changed since it was called last.
take_change :: proc(b: ^Buffer) -> (change: Change, ok: bool) {
	change, ok = b.changed.?
	b.changed = nil
	return
}

// changes_since returns what changed after version, in lines and in bytes: all
// outside is the same, only moved. Unlike take_change anybody may ask. It is
// not ok when nothing changed. When version is older than the log, everything
// from the first change on counts as changed, and old_end is UNKNOWN.
changes_since :: proc(b: ^Buffer, version: u64) -> (lines, bytes: Change, ok: bool) {
	from := len(b.log)
	for from > 0 && b.log[from - 1].version > version do from -= 1
	for step in b.log[from:] {
		lines = _compose(lines, step.lines) if ok else step.lines
		bytes = _compose(bytes, step.bytes) if ok else step.bytes
		ok = true
	}
	if ok && b.log[from].merged {
		lines = {lines.first, UNKNOWN, rope.line_count(b.text)}
		bytes = {bytes.first, UNKNOWN, rope.length(b.text)}
	}
	return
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

// forget_steps makes the text as it is the first one there was.
forget_steps :: proc(b: ^Buffer) {
	_forget(b, &b.undo)
	_forget(b, &b.redo)
	rope.release(b.pool, b.tail)
	b.tail = nil
	group_end(b)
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
	for e, i in entries {
		b.last_state += 1
		next := entries[i + 1].text if i + 1 < len(entries) else b.text
		append(&b.undo, _replaced(b, e.text, next, b.last_state, e.at))
	}
	b.last_state += 1
	b.state = b.last_state
}

// keep_redo turns what redo leads to into steps that undo reaches. A change that
// nobody typed, and that would forget the redo history, then loses nothing. The
// text stays as it is.
keep_redo :: proc(b: ^Buffer) {
	if len(b.redo) == 0 do return
	text, state, version, group, changed := rope.retain(b.text), b.state, b.version, b.group, b.changed
	at := b.redo[len(b.redo) - 1].at
	log := b.log // the text only seems to change here
	b.log = nil
	for len(b.redo) > 0 do _step(b, &b.redo, &b.undo)
	delete(b.log)
	b.log = log
	append(&b.undo, _replaced(b, b.text, text, b.state, at))
	b.text, b.state, b.version, b.group, b.changed = text, state, version, group, changed
}

// text_of finds the text that state names, borrowed. It fails when the history
// does not have it any more, or not exactly because of extend.
text_of :: proc(b: ^Buffer, state: u64) -> (text: ^rope.Node, ok: bool) {
	if state == b.state do return b.text, true
	if b.tail != nil do return nil, false
	#reverse for m in b.undo do if m.state == state do return m.text, true
	for m in b.redo do if m.state == state do return m.text, true
	return nil, false
}

// _replaced is the moment of old, which next took the place of as a whole.
@(private)
_replaced :: proc(b: ^Buffer, old, next: ^rope.Node, state: u64, at: int) -> Moment {
	lines := Change{0, rope.line_count(old), rope.line_count(next)}
	return {old, state, at, lines, {0, rope.length(old), rope.length(next)}, rope.length(b.tail)}
}

@(private)
_step :: proc(b: ^Buffer, from, to: ^[dynamic]Moment) -> (at: int, ok: bool) {
	moment := pop_safe(from) or_return
	group_end(b)
	back := Change{moment.change.first, moment.change.new_end, moment.change.old_end}
	bytes := Change{moment.bytes.first, moment.bytes.new_end, moment.bytes.old_end}
	append(to, Moment{b.text, b.state, moment.at, back, bytes, rope.length(b.tail)})
	b.text, b.state = moment.text, moment.state
	if since := rope.slice(b.pool, b.tail, moment.tail, rope.length(b.tail)); since != nil {
		b.text = _appended(b.pool, moment.text, since)
		rope.release(b.pool, moment.text)
		rope.release(b.pool, since)
	}
	b.version += 1
	_note(b, back, bytes)
	return min(moment.at, rope.length(b.text)), true
}

@(private)
_appended :: proc(pool: ^rope.Pool, text, more: ^rope.Node) -> ^rope.Node {
	size := rope.length(text)
	return rope.splice(pool, text, size, size, more)
}

// _change finds the lines of an edit that made new of old by changing bytes.
@(private)
_change :: proc(old, new: ^rope.Node, bytes: Change) -> Change {
	starts_line :: proc(text: ^rope.Node, offset: int) -> (line: int, ok: bool) {
		line = rope.line_of(text, offset)
		return line, rope.line_start(text, line) == offset
	}
	first, a := starts_line(old, bytes.first)
	before, b := starts_line(old, bytes.old_end)
	after, c := starts_line(new, bytes.new_end)
	// Whole lines came and went: the one behind them is still the same.
	if a && b && c do return {first, before, after}
	return {first, before + 1, after + 1}
}

// _compose returns first and then second as one change.
@(private)
_compose :: proc(first, second: Change) -> Change {
	return {
		first   = min(first.first, second.first),
		old_end = first.old_end + max(second.old_end - first.new_end, 0),
		new_end = second.new_end + max(first.new_end - second.old_end, 0),
	}
}

@(private)
_note :: proc(b: ^Buffer, change, bytes: Change) {
	earlier, ok := b.changed.?
	b.changed = _compose(earlier, change) if ok else change
	if len(b.log) == LOG_MAX {
		HALF :: LOG_MAX / 2
		merged := b.log[0]
		for step in b.log[1:HALF] {
			merged = {step.version, _compose(merged.lines, step.lines), _compose(merged.bytes, step.bytes), true}
		}
		b.log[0] = merged
		remove_range(&b.log, 1, HALF)
	}
	append(&b.log, Step{b.version, change, bytes, false})
}

@(private)
_forget :: proc(b: ^Buffer, moments: ^[dynamic]Moment) {
	for m in moments do rope.release(b.pool, m.text)
	clear(moments)
}
