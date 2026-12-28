package file

// What happens when somebody else changes what is open here. A document without
// unsaved changes gets the new text, and undo brings the old one back. One with
// unsaved changes is never touched: the status line says so until it is solved.
//
// This is for every document whose source has a stamp, so also for directories.

import "core:fmt"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import "core:time"
import "tzt:disk"
import "tzt:editor"
import "tzt:watch"

// BEGIN_MS keeps the start of the watching thread behind the first frame.
@(private)
BEGIN_MS :: 50

// A change is acted on once nothing more was heard of for QUIET, and only when
// the file is then still the one that was looked at. So a file is not taken
// while its writer writes; one that never stops is taken when it pauses.
@(private)
QUIET :: 100 * time.Millisecond

// After a reload that took long, the next one waits REST times as long.
@(private)
REST :: 4

// AUTO_MAX is the largest file that is read again without being asked.
@(private)
AUTO_MAX :: 64 * 1024 * 1024

@(private)
TIMER_BEGIN :: "file-watch"
@(private)
TIMER_ACT :: "file-outside"

Files :: struct {
	e:       ^editor.Editor,
	watcher: watch.Watcher,
	places:  [dynamic]^Place,
}

@(private)
Trouble :: enum {
	None,
	Changed, // and there are unsaved changes
	Too_Large, // changed, to more than is read without being asked
	Removed,
	Unreadable,
	Unwatched, // nothing is wrong yet, but changes may go unnoticed
}

// Place is a watched path with the document that shows it.
@(private)
Place :: struct {
	files:    ^Files, // nil: forgotten while a reload runs, which then frees it
	path:     string,
	document: u64,
	look:     watch.Look, // the last one
	news:     bool, // look has not been acted on
	busy:     bool, // a reload runs
	checking: bool, // and it only compares
	due:      time.Tick, // when to act on it
	rested:   time.Tick, // not before this
	started:  time.Tick,
	trouble:  Trouble,
}

@(private)
_add_outside :: proc(e: ^editor.Editor) -> ^Files {
	f := new(Files)
	f.e = e
	watch.init(&f.watcher, &e.jobs, f, _looked)
	editor.add_hook(e, {on_open = _opened, on_change = _changed, on_save = _saved, on_close = _closed, data = f})
	editor.add_command(e, "changes", {run = _cmd_changes, description = "how the text differs from what is on the disk"})
	return f
}

remove :: proc(f: ^Files) {
	watch.stop(&f.watcher)
	editor.cancel_timer(f.e, TIMER_BEGIN)
	editor.cancel_timer(f.e, TIMER_ACT)
	for place in f.places do _free_place(place)
	delete(f.places)
	free(f)
}

@(private)
_free_place :: proc(place: ^Place) {
	place.files = nil
	if place.busy do return
	delete(place.path)
	free(place)
}

@(private)
_watchable :: proc(d: ^editor.Document) -> bool {
	return d.source.stamp != nil && filepath.is_abs(d.path)
}

@(private)
_place_of :: proc(f: ^Files, d: ^editor.Document) -> ^Place {
	for place in f.places do if place.document == d.id do return place
	return nil
}

@(private)
_opened :: proc(e: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	f := (^Files)(data)
	if !_watchable(d) do return
	if place := _place_of(f, d); place != nil {
		// Loaded again because the person asked for it.
		_settle(place, d, .None)
		return
	}
	_begin_soon(f)
}

@(private)
_begin_soon :: proc(f: ^Files) {
	if editor.timer_active(f.e, TIMER_BEGIN) do return
	editor.schedule_timer(f.e, TIMER_BEGIN, BEGIN_MS, proc(_: ^editor.Editor, data: rawptr) {_begin((^Files)(data))}, f)
}

// _begin watches every document that is not watched yet.
@(private)
_begin :: proc(f: ^Files) {
	for d in f.e.documents {
		if !_watchable(d) || _place_of(f, d) != nil do continue
		place := new(Place)
		place^ = {files = f, path = strings.clone(d.path), document = d.id}
		append(&f.places, place)
		if !watch.add(&f.watcher, place.path) do _settle(place, d, .Unwatched)
	}
}

@(private)
_forget :: proc(f: ^Files, place: ^Place) {
	watch.remove(&f.watcher, place.path)
	for other, i in f.places do if other == place {
		unordered_remove(&f.places, i)
		break
	}
	_free_place(place)
}

@(private)
_closed :: proc(e: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	f := (^Files)(data)
	if place := _place_of(f, d); place != nil do _forget(f, place)
}

@(private)
_saved :: proc(e: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	f := (^Files)(data)
	place := _place_of(f, d)
	if place != nil && place.path == d.path {
		// What was wrong before is overwritten now. The watcher will report our
		// own file, whose stamp is the one the document has.
		_settle(place, d, .None)
		return
	}
	if place != nil {
		_forget(f, place)
		editor.set_notice(d, "")
	}
	if _watchable(d) do _begin_soon(f)
}

// _changed: a document whose changes were taken back can have the new text.
@(private)
_changed :: proc(e: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	place := _place_of((^Files)(data), d)
	if place != nil && place.trouble == .Changed && !editor.modified(d) do _act_soon(place)
}

@(private)
_looked :: proc(data: rawptr, path: string, look: watch.Look) {
	for place in (^Files)(data).places do if place.path == path {
		place.look = look
		_act_soon(place)
		return
	}
}

@(private)
_act_soon :: proc(place: ^Place) {
	now := time.tick_now()
	place.news = true
	place.due = time.tick_add(now, QUIET)
	if time.tick_diff(place.due, place.rested) > 0 do place.due = place.rested
	_arm(place.files)
}

// _arm sets the timer for the place that is due first.
@(private)
_arm :: proc(f: ^Files) {
	next: ^Place
	for place in f.places {
		if !place.news || place.busy do continue
		if next == nil || time.tick_diff(place.due, next.due) > 0 do next = place
	}
	if next == nil {
		editor.cancel_timer(f.e, TIMER_ACT)
		return
	}
	left := max(time.tick_diff(time.tick_now(), next.due), 0)
	delay := int((left + time.Millisecond - 1) / time.Millisecond)
	editor.schedule_timer(f.e, TIMER_ACT, delay, proc(_: ^editor.Editor, data: rawptr) {_act((^Files)(data))}, f)
}

@(private)
_act :: proc(f: ^Files) {
	now := time.tick_now()
	// A reload can end at once, but it never adds or removes a place.
	for place in f.places {
		if place.news && !place.busy && time.tick_diff(place.due, now) >= 0 do _judge(place)
	}
	_arm(f)
}

// _judge decides what the last look at the disk means for the document.
@(private)
_judge :: proc(place: ^Place) {
	e, look := place.files.e, place.look
	d := editor.document_of_id(e, place.document)
	if d == nil do return
	if d.saving {
		// The stamp belongs to the save now; there is no telling before it ends.
		place.due = time.tick_add(time.tick_now(), QUIET)
		return
	}
	place.news = false
	switch stamp := d.source.stamp(d.source_state); {
	case !look.exists && look.problem != nil:
		_settle(place, d, .Unreadable, string(posix.strerror(look.problem)))
	case !look.exists:
		_settle(place, d, .None if stamp == 0 else .Removed)
	case disk.stamp(look.identity) == stamp:
		_settle(place, d, .None if look.problem == nil else .Unwatched)
	case look.identity.size > AUTO_MAX:
		_settle(place, d, .Changed if editor.modified(d) else .Too_Large)
	case:
		place.busy = true
		place.checking = editor.modified(d)
		place.started = time.tick_now()
		seen := disk.stamp(look.identity)
		if place.checking {
			editor.check_document(e, d, place, _reloaded, seen)
		} else {
			editor.reload_document(e, d, place, _reloaded, stamp = seen)
		}
	}
}

@(private)
_reloaded :: proc(e: ^editor.Editor, data: rawptr, d: ^editor.Document, result: editor.Reload, message: string) {
	place := (^Place)(data)
	place.busy = false
	if place.files == nil {
		_free_place(place)
		return
	}
	now := time.tick_now()
	place.rested = time.tick_add(now, REST * time.tick_diff(place.started, now))
	switch result {
	case .Reloaded:
		_settle(place, d, .None)
		if _in_view(e.root_pane, d) do editor.say(e, "%s: changed outside, loaded again (u: back to the old text)", filepath.base(place.path))
	case .Unchanged:
		_settle(place, d, .None)
	case .Edited:
		if place.checking && editor.modified(d) do _settle(place, d, .Changed)
		else do _act_soon(place) // typed while loading, or taken back since
	case .Saved, .Superseded:
		_act_soon(place)
	case .Moved_On: // the watcher tells what it is now
	case .Missing:
		_settle(place, d, .Removed)
	case .Failed:
		_settle(place, d, .Unreadable, message)
	case .Closed: // the hook has told already, see files == nil
	}
	_arm(place.files)
}

// _settle records how place stands and keeps it in the status line. The message
// line hears it once.
@(private)
_settle :: proc(place: ^Place, d: ^editor.Document, trouble: Trouble, problem := "") {
	e := place.files.e
	told := place.trouble == trouble
	place.trouble = trouble
	notice := ""
	switch trouble {
	case .None:
	case .Changed:
		notice = "changed outside, see :changes"
	case .Too_Large:
		notice = "changed outside, :e loads it"
	case .Removed:
		notice = "removed outside"
	case .Unreadable:
		notice = fmt.tprintf("changed outside, not read: %s", problem)
	case .Unwatched:
		notice = "not watched"
	}
	editor.set_notice(d, notice)
	if told || trouble == .None || !_in_view(e.root_pane, d) do return
	name := filepath.base(place.path)
	#partial switch trouble {
	case .Changed:
		editor.fail(e, "%s was changed outside; your unsaved changes stay (:changes compares, :e! takes the other)", name)
	case .Too_Large:
		editor.fail(e, "%s was changed outside and is too large to load by itself (:e loads it)", name)
	case .Removed:
		editor.fail(e, "%s was removed outside; its text is still here (:w! writes it)", name)
	case .Unreadable:
		editor.fail(e, "%s was changed outside but cannot be read: %s", name, problem)
	case .Unwatched:
		editor.fail(e, "%s cannot be watched: changes from outside may go unnoticed", name)
	}
}

@(private)
_in_view :: proc(node: ^editor.Split_Node, d: ^editor.Document) -> bool {
	if node == nil do return false
	if node.is_leaf do return node.pane.document == d
	return _in_view(node.first, d) || _in_view(node.second, d)
}
