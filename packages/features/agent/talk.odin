package agent

// The conversation as a document, and the turns in it.
//
// While a turn runs its text is only added to, so nothing that is typed or
// remembered elsewhere moves. The next prompt gets its marker when the turn is
// over. All above that marker is history: it is never sent.

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:time"
import "tzt:editor"
import "tzt:jobs"
import "tzt:process"
import "tzt:rope"
import "tzt:rpc"

@(private)
YOU :: "you"

// MARKER stands above the prompt.
@(private)
MARKER :: "=== " + YOU + " ==="

// THINKING stands before a thought, PLAN above one, and REFUSED before a file.
@(private)
THINKING :: "(thinking) "
@(private)
PLAN :: "plan:"
@(private)
REFUSED :: "* refused to write "

// TOOL_LINES is how much of the output of a tool is written down.
@(private)
TOOL_LINES :: 40

@(private)
Voice :: enum {
	None,
	Said,
	Thought,
	Work,
	Letter, // from one session to another
}

// Area is where the prompt is, for the save, which runs on another thread. It
// belongs to the document.
@(private)
Area :: struct {
	e:         ^editor.Editor, // set together with above
	name, cwd: string,
	page:      Page, // only for the owner's thread
	orders:    [dynamic]Order, // the commands of the agent; as page
	mutex:     sync.Mutex, // for all below
	at:        int, // the prompt starts here; -1: there is none now
	above:     ^rope.Node, // the text then, of which all before at is history
	prompt:    string, // what was saved
	message:   string, // that as the inside of a JSON string
	attached:  []Attachment, // the files that go along
	here:     string, // the line of _mention, for this prompt or the next; "": none
}

@(private)
_forget_area :: proc(state: rawptr) {
	area := (^Area)(state)
	if area.above != nil do rope.release(&area.e.pool, area.above)
	delete(area.name)
	delete(area.cwd)
	delete(area.prompt)
	delete(area.message)
	_free_attachments(area.attached)
	delete(area.here)
	_free_orders(&area.orders)
	delete(area.orders)
	_free_page(&area.page)
	free(area)
}

// _prompt_start returns where the prompt starts in text. When the history was
// edited it is below the last marker. -1: there is none.
@(private)
_prompt_start :: proc(area: ^Area, text: ^rope.Node) -> int {
	if area.at < 0 do return -1
	if _same_start(area.above, text, area.at) do return area.at
	line := "\n" + MARKER + "\n"
	whole := string(rope.read(text, 0, make([]u8, rope.length(text), context.temp_allocator)))
	at := strings.last_index(whole, line)
	return at + len(line) if at >= 0 else -1
}

// _close_prompt lets nothing be sent until _open_prompt, and returns where the
// prompt was, or -1.
@(private)
_close_prompt :: proc(area: ^Area, text: ^rope.Node) -> int {
	sync.guard(&area.mutex)
	start := _prompt_start(area, text)
	area.at = -1
	return start
}

// _entry leads to the end of the prompt, from the history and when nothing was
// typed yet. Else, and while there is no prompt, typing starts at the cursor.
@(private)
_entry :: proc(state: rawptr, text: ^rope.Node, cursor: int) -> int {
	area := (^Area)(state)
	sync.guard(&area.mutex)
	start := _prompt_start(area, text)
	if start < 0 do return cursor
	_, typed := _typed(area, text, start)
	return cursor if cursor >= start && typed else rope.length(text)
}

// _typed returns the prompt that starts at start, and whether the person wrote
// any of it.
@(private)
_typed :: proc(area: ^Area, text: ^rope.Node, start: int) -> (prompt: string, typed: bool) {
	size := rope.length(text) - start
	prompt = strings.trim_space(string(rope.read(text, start, make([]u8, size, context.temp_allocator))))
	return prompt, prompt != "" && prompt != area.here
}

@(private)
_same_start :: proc(a, b: ^rope.Node, size: int) -> bool {
	if rope.length(a) < size || rope.length(b) < size do return false
	for at := 0; at < size; {
		x, x_start := rope.chunk_at(a, at)
		y, y_start := rope.chunk_at(b, at)
		x, y = x[at - x_start:], y[at - y_start:]
		count := min(len(x), len(y), size - at)
		if string(x[:count]) != string(y[:count]) do return false
		at += count
	}
	return true
}

// _save_prompt takes the prompt out of the text. It is sent by _begin_turn, on
// the owner's thread, once the person agreed that the agent does not see what
// is not saved.
@(private)
_save_prompt :: proc(s: ^editor.Save) -> editor.Save_Status {
	area := (^Area)(s.state)
	prompt, problem := _written(area, s.text)
	if problem != "" {
		s.message = strings.clone(problem)
		return .Failed
	}
	if len(prompt) > rpc.MAX_MESSAGE_BYTES / 2 {
		s.message = fmt.aprintf("The prompt is too long: %d bytes", len(prompt))
		return .Failed
	}
	b := strings.builder_make(context.temp_allocator)
	for path in s.unsaved do if strings.has_prefix(path, "/") do fmt.sbprintf(&b, "  %s\n", path)
	if strings.builder_len(b) > 0 && !s.force {
		plan := fmt.tprintf(
			"Send this to %s although these files have unsaved changes?\n\n%s\nThe agent works with the files on the disk, so it may not see those changes.\nWhat it writes to them through tzt is refused.\n",
			area.name, strings.to_string(b),
		)
		if plan != s.agreed {
			s.plan = strings.clone(plan)
			return .Needs_Consent
		}
	}
	attached := _read_attachments(prompt, area.cwd) // may take long, so nobody waits for it
	sync.guard(&area.mutex)
	delete(area.prompt)
	delete(area.message)
	_free_attachments(area.attached)
	area.prompt, area.message = strings.clone(prompt), rpc.escape(prompt, context.allocator)
	area.attached = attached
	s.message = strings.clone("")
	return .Saved
}

// _written returns the prompt in text, or why there is none to send.
@(private)
_written :: proc(area: ^Area, text: ^rope.Node) -> (prompt, problem: string) {
	sync.guard(&area.mutex)
	if area.at < 0 do return "", fmt.tprintf("%s is still at work (:agent-cancel stops it)", area.name)
	start := _prompt_start(area, text)
	if start < 0 do return "", "The line \"" + MARKER + "\" is gone. Write it above what is to be sent"
	typed: bool
	prompt, typed = _typed(area, text, start)
	if !typed do return "", "There is nothing to send below \"" + MARKER + "\""
	return strings.clone(_in_order(prompt, area.here), context.temp_allocator), ""
}

// _occupied tells whether the agent has the end of the conversation: there is no
// prompt now.
@(private)
_occupied :: proc(t: ^Talk) -> bool {
	return _turn(t) != nil || t.replay.id != ""
}

// _place returns where what the agent says now goes: -1 is the end, and
// between turns it is above the prompt. It is not ok while a prompt is being
// saved, and when its marker is gone.
@(private)
_place :: proc(t: ^Talk) -> (at: int, ok: bool) {
	d := _document(t)
	if d == nil do return -1, false
	if t.child != nil || _occupied(t) do return -1, true
	if d.saving do return -1, false
	page := &t.area.page
	_follow_edits(page, d)
	sync.lock(&t.area.mutex)
	start := _prompt_start(t.area, d.text)
	sync.unlock(&t.area.mutex)
	above := len("\n" + MARKER + "\n")
	if start < above || len(page.parts) < 3 || page.parts[len(page.parts) - 2].start != start - above + 1 do return -1, false
	read: [len("\n" + MARKER + "\n")]u8
	if string(rope.read(d.text, start - above, read[:])) != "\n" + MARKER + "\n" do return -1, false
	return start - above, true
}

@(private)
_hears :: proc(t: ^Talk) -> bool {
	_, ok := _place(t)
	return ok
}

// _newest returns the part that was added last.
@(private)
_newest :: proc(t: ^Talk) -> int {
	return len(t.area.page.parts) - (3 if t.aside && !_occupied(t) else 1)
}

// _put adds text to the conversation. What has no place waits for the next
// turn.
@(private)
_put :: proc(t: ^Talk, text: string) {
	if text == "" do return
	at, ok := _place(t)
	switch {
	case !ok: if t.child == nil do strings.write_string(&t.late, text)
	case at < 0: _append(t, text)
	case: _insert(t, at, text)
	}
}

// _insert adds text at the empty line above the prompt. The person may be
// typing below, and notices nothing of it there. A line that is not finished
// ends before that empty line all the same.
@(private)
_insert :: proc(t: ^Talk, at: int, text: string) {
	d, page := _document(t), &t.area.page
	at, text := at, text
	if !t.aside {
		t.aside, t.fresh = true, true
		text = strings.concatenate({"\n", text}, context.temp_allocator)
	}
	unfinished := !t.at_start
	t.at_start = text[len(text) - 1] == '\n'
	switch {
	case unfinished:
		at -= 1
		if t.at_start do text = text[:len(text) - 1] // it is there
	case !t.at_start: text = strings.concatenate({text, "\n"}, context.temp_allocator)
	}
	if t.kind == .Prompt do t.kind = .Work
	below := len(page.parts) - 2 // the marker and the prompt
	if t.fresh || page.parts[below - 1].kind != t.kind {
		inject_at(&page.parts, below, Passage{kind = t.kind, start = at})
		below += 1
	}
	t.fresh = false
	editor.insert_text(t.a.e, d, at, text)
	for &part in page.parts[below:] do part.start += len(text)
	page.version = d.version
	page.dirty = min(page.dirty, at)
	sync.guard(&t.area.mutex)
	area := t.area
	area.at = page.parts[below].start + len(MARKER + "\n")
	rope.release(&t.a.e.pool, area.above)
	area.above = rope.retain(d.text)
}

@(private)
_append :: proc(t: ^Talk, text: string) {
	d := _document(t)
	if d == nil do return
	e := t.a.e
	page := &t.area.page
	if t.fresh || page.parts[len(page.parts) - 1].kind != t.kind do _start_part(page, d, t.kind)
	t.fresh = false
	_follow_edits(page, d)
	page.dirty = min(page.dirty, rope.length(d.text))
	// The cursor stays where the person types.
	follow := d.state == t.touched && !(e.current == d && e.mode == editor.INSERT)
	editor.append_text(e, d, text, follow)
	page.version = d.version
	t.at_start = text[len(text) - 1] == '\n'
}

@(private)
_put_line :: proc(t: ^Talk, format: string, arguments: ..any) {
	if !t.at_start do _put(t, "\n")
	_put(t, fmt.tprintf(format, ..arguments))
	_put(t, "\n")
}

// _put_note is for what tzt itself has to say. Who spoke goes on after it.
@(private)
_put_note :: proc(t: ^Talk, kind: Part_Kind, format: string, arguments: ..any) {
	if !t.at_start do _put(t, "\n")
	format := format
	if strings.has_prefix(format, "\n") {
		_put(t, "\n") // still part of what is above
		format = format[1:]
	}
	before := t.kind
	t.kind = kind
	_put_line(t, format, ..arguments)
	t.kind = before
}

// _speak starts a paragraph when somebody else speaks than before.
@(private)
_speak :: proc(t: ^Talk, voice: Voice) {
	if t.voice == voice do return
	if !t.at_start do _put(t, "\n")
	if t.voice != .None do _put(t, "\n")
	t.voice = voice
	switch voice {
	case .None, .Said, .Letter: t.kind = .Said
	case .Thought: t.kind = .Thought
	case .Work: t.kind = .Work
	}
	if voice == .Thought do _put(t, THINKING)
}

// _put_mark adds a line that stands out. What comes after it is of the kind
// below.
@(private)
_put_mark :: proc(t: ^Talk, line: string, kind, below: Part_Kind) {
	d := _document(t)
	if d == nil do return
	if !t.at_start do _append(t, "\n")
	_append(t, "\n")
	t.kind, t.fresh = kind, true
	_append(t, fmt.tprintf("%s\n", line))
	t.kind, t.fresh = below, true
}

// _show_prompt opens the next prompt, with what is waiting for it. text is one
// that was not sent after all.
@(private)
_show_prompt :: proc(t: ^Talk, text: string) {
	_put_mark(t, MARKER, .You, .Prompt)
	_open_prompt(t, text)
}

// _open_prompt is _show_prompt below a marker that is there.
@(private)
_open_prompt :: proc(t: ^Talk, text: string) {
	d := _document(t)
	if d == nil do return
	at := rope.length(d.text)
	b := strings.builder_make(context.temp_allocator)
	if text != "" do fmt.sbprintf(&b, "%s\n", text)
	for context_text in t.next {
		strings.write_string(&b, context_text)
		delete(context_text)
	}
	clear(&t.next)
	if strings.builder_len(b) > 0 do editor.mark_modified(d)
	strings.write_string(&b, "\n")
	if here := t.area.here; here != "" do _append(t, fmt.tprintf("%s\n\n", here))
	sync.lock(&t.area.mutex)
	t.area.e = t.a.e
	if t.area.above != nil do rope.release(&t.a.e.pool, t.area.above)
	t.area.above, t.area.at = rope.retain(d.text), at
	sync.unlock(&t.area.mutex)
	_append(t, strings.to_string(b))
	t.voice, t.aside = .None, false
}

// _begin_turn sends what _save_prompt took, as soon as the agent is ready and
// there is a snapshot.
@(private)
_begin_turn :: proc(t: ^Talk) {
	a, d := t.a, _document(t)
	if editor.modified(d) {
		editor.fail(a.e, "Not sent: the prompt was changed meanwhile. :w sends it")
		return
	}
	if _taking_back(a) {
		editor.mark_modified(d)
		editor.fail(a.e, "Not sent: changes are being taken back. :w sends it")
		return
	}
	turn := new(Turn)
	turn.number = len(t.turns) + 1
	area := t.area
	sync.lock(&area.mutex)
	start := _prompt_start(area, d.text)
	written: string
	if start >= 0 do written, _ = _typed(area, d.text, start)
	area.at = -1
	rope.release(&a.e.pool, area.above)
	area.above = nil
	turn.prompt, turn.message = area.prompt, area.message
	area.prompt, area.message = "", ""
	turn.attached, area.attached = area.attached, nil
	delete(area.here)
	area.here = ""
	sync.unlock(&area.mutex)
	if start >= 0 && written != turn.prompt { // the conversation shows what was sent
		node := rope.from_bytes(&a.e.pool, transmute([]u8)fmt.tprintf("%s\n", turn.prompt))
		defer rope.release(&a.e.pool, node)
		editor.change_document(a.e, d, {{start, rope.length(d.text), node}})
		d.saved = d.state
	}
	for other in a.talks do if theirs := _turn(other); theirs != nil {
		theirs.company, turn.company = true, true
	}
	append(&t.turns, turn)
	_use(t)
	t.touched = d.state
	last: [1]u8
	t.at_start = string(rope.read(d.text, rope.length(d.text) - 1, last[:])) == "\n"
	t.voice, t.garbled, t.aside, t.letter = .None, 0, false, -1
	for &plan in t.plans do plan.told = false
	// Who sends wants to see the answer, wherever in the prompt the cursor was.
	if !(a.e.current == d && a.e.mode == editor.INSERT) do editor.move(d, rope.length(d.text))
	_put_mark(t, fmt.tprintf("=== %s ===", t.name), .They, .Said)
	turn.began, turn.head = time.tick_now(), len(area.page.parts) - 1
	if strings.builder_len(t.late) > 0 {
		_put_line(t, "(said since the last turn)\n%s", strings.to_string(t.late))
		strings.builder_reset(&t.late)
	}
	lines := strings.count(turn.prompt, "\n") + 1
	editor.say(a.e, "Sent %d %s to %s", lines, "line" if lines == 1 else "lines", t.name)
	_block_reviews(a)
	_take_snapshot(t)
	_advance(t)
}

// _advance does the next thing that the turn needs before it can be sent.
@(private)
_advance :: proc(t: ^Talk) {
	defer _tell(t)
	turn := _turn(t)
	if turn == nil || turn.phase != .Preparing do return
	switch t.state {
	case .Off:
		_start(t)
	case .Connected:
		_open_session(t)
	case .Starting, .Opening:
	case .Ready:
		if !turn.photographed || t.choosing != 0 do return
		turn.phase, t.refused = .Running, false
		files := strings.builder_make(context.temp_allocator)
		said := _write_attachments(&files, turn.attached, t.able)
		for line in strings.split_lines_iterator(&said) do _put_note(t, .Note, "%s", line)
		_ask(t, .Prompt, "session/prompt", fmt.tprintf(
			`{{"sessionId":"%s","prompt":[{{"type":"text","text":"%s"}}%s]}}`, rpc.escape(t.session), turn.message, strings.to_string(files),
		))
		delete(turn.message)
		turn.message = ""
		_free_attachments(turn.attached)
		turn.attached = nil
	}
}

// _tell says in the status line what the conversation waits for, and also in
// that of the conversation which a child belongs to.
@(private)
_tell :: proc(t: ^Talk) {
	defer if t.child != nil do _tell(t.child.root)
	d := _document(t)
	if d == nil do return
	notice := ""
	if turn := _turn(t); turn != nil do switch turn.phase {
	case .Preparing: notice = "starting" if turn.photographed else "taking a snapshot"
	case .Running: notice = "answering"
	case .Cancelling: notice = "stopping"
	case .Settling: notice = "looking at what changed"
	case .Over:
	}
	else if t.child != nil do notice = _child_state(t)
	else if t.replay.id != "" do notice = "loading"
	else if t.state == .Starting || t.state == .Opening do notice = "starting"
	else do notice = _left_running(t)
	for q in t.a.questions do if q.talk == t || _root(q.talk) == t do notice = "asks permission, Ctrl-g p" if q.form == nil else "has a question, Ctrl-g p"
	editor.set_notice(d, notice)
	d.growing = _turn(t) != nil || t.child != nil && _runs(t)
	if t.child == nil do _show_agents(t.a)
}

// _end_turn is for when no more comes for it. A prompt that was never sent
// goes back into the next one.
@(private)
_end_turn :: proc(t: ^Talk) {
	turn := _turn(t)
	if turn == nil do return
	_end_questions(t, "the turn is over")
	_drop_files(t)
	if turn.phase == .Cancelling do _expect_nothing(t)
	turn.again ||= turn.phase == .Preparing
	if turn.phase == .Preparing || turn.before == "" {
		_close_turn(t)
		return
	}
	turn.phase = .Settling
	if t.filing == nil do _take_snapshot(t) // else _file_done does, so that a last write is in it
	_tell(t)
}

@(private)
_close_turn :: proc(t: ^Talk) {
	SHOWN :: 5
	turn := _turn(t)
	again := turn.prompt if turn.again else ""
	if len(turn.changes) > 0 {
		t.voice = .None
		_put_note(t, .Changes, "\n[%d %s changed. :agent-review shows it, :agent-undo takes it back]", len(turn.changes), "file" if len(turn.changes) == 1 else "files")
		t.kind = .Changes
		for change, i in turn.changes {
			if i == SHOWN {
				_put_line(t, "  and %d more", len(turn.changes) - SHOWN)
				break
			}
			_put_line(t, "  %s/%s:1", strings.trim_suffix(turn.root, "/"), _clone_visible(change.path, context.temp_allocator))
		}
	}
	for tool in t.tools do _free_tool(tool)
	clear(&t.tools)
	touched := t.touched
	d := _document(t)
	if d != nil && turn.head < len(t.area.page.parts) {
		head := &t.area.page.parts[turn.head]
		delete(head.info)
		seconds := int(time.duration_seconds(time.tick_since(turn.began)))
		took := fmt.tprintf("%d min %d s", seconds / 60, seconds % 60) if seconds >= 60 else fmt.tprintf("%d s", seconds)
		changed := len(turn.changes)
		head.info = strings.clone(took) if changed == 0 else fmt.aprintf("%d %s · %s", changed, "file" if changed == 1 else "files", took)
		_repaint(&t.area.page, turn.head)
	}
	if d != nil && d.state != touched do _put_note(t, .Note, "[what was typed above while %s answered was not sent]", t.name)
	_show_prompt(t, again)
	turn.phase = .Over
	_tell(t)
	_block_reviews(t.a)
	if e := t.a.e; again == "" && e.current != d && !e.prompt.active && !e.message.error do editor.say(e, "%s is done (Ctrl-g g)", t.name)
}

@(private)
_cmd_cancel :: proc(e: ^editor.Editor, data: rawptr, _: string, _: bool) {
	a := (^Agent)(data)
	if child := _shown_in(a, e.current); child != nil && child.child != nil {
		_stop_child(child)
		return
	}
	if term := _terminal_in_view(a); term != nil {
		if term.process == nil {
			editor.fail(e, "It is over already")
			return
		}
		term.stopped = true
		process.stop(term.process)
		editor.say(e, "Asked the command to stop")
		return
	}
	t := _talk_here(a)
	turn := _turn(t) if t != nil else nil
	if t != nil && t.replay.id != "" {
		_stop_replay(t)
		editor.say(e, "Not loaded")
		return
	}
	if turn == nil && t != nil && t.state == .Ready && len(t.children) > 0 {
		_cancel_session(t) // what it does with the results of its children; nothing confirms it
		_tell(t)
		return
	}
	if turn == nil && t != nil && _running_terminals(t) > 0 {
		editor.say(e, "Asked %s to stop", "the command" if _running_terminals(t) == 1 else "the commands")
		_stop_terminals(t)
		return
	}
	if turn == nil {
		editor.fail(e, "No agent is answering")
		return
	}
	switch turn.phase {
	case .Preparing:
		if t.taking != nil do sync.atomic_store(&t.taking.cancelled, true)
		_put_note(t, .Stop, "[not sent]")
		_end_turn(t)
		editor.say(e, "Not sent")
	case .Running:
		turn.phase = .Cancelling
		_cancel_session(t)
		_expect_within(t, t.a.cancel_ms)
		_tell(t)
	case .Cancelling:
		editor.say(e, "%s was asked to stop already", t.name)
	case .Settling, .Over:
		editor.say(e, "%s has stopped already", t.name)
	}
}

// Snapshot_Job takes the snapshot of a turn: before it when it is preparing,
// after it when it is settling.
@(private)
Snapshot_Job :: struct {
	e:         ^editor.Editor,
	talk:      ^Talk, // nil: the conversation is gone
	snapshot:  ^Snapshot,
	directory: string,
	turn:      int,
	after:     bool,
	cancelled: bool, // atomic
	problem:   string,
	changes:   []Change,
	unknown:   []string,
}

@(private)
_take_snapshot :: proc(t: ^Talk) {
	if t.taking != nil do return // one that nobody needs; _snapshot_done takes the next
	turn := _turn(t)
	job := new(Snapshot_Job)
	job.e, job.talk, job.snapshot = t.a.e, t, t.snapshot
	job.directory = strings.clone(t.cwd)
	job.turn, job.after = turn.number, turn.phase == .Settling
	t.taking = job
	jobs.start(&t.a.e.jobs, job, proc(data: rawptr) {
		job := (^Snapshot_Job)(data)
		compared: Compared
		job.problem = _take(job.snapshot, job.directory, &job.cancelled, &compared if job.after else nil)
		job.changes, job.unknown = compared.changes, compared.unknown
	}, _snapshot_done)
}

@(private)
_snapshot_done :: proc(data: rawptr) {
	job := (^Snapshot_Job)(data)
	defer {
		delete(job.directory)
		delete(job.problem)
		_free_changes(job.changes)
		_delete_all(job.unknown)
		free(job)
	}
	t := job.talk
	if t == nil {
		_free_snapshot(job.snapshot)
		free(job.snapshot)
		return
	}
	t.taking = nil
	turn := _turn(t)
	if turn == nil || turn.phase == .Over do return
	if turn.number != job.turn || job.after != (turn.phase == .Settling) {
		_take_snapshot(t)
		return
	}
	turn.problem, job.problem = job.problem, ""
	if job.after {
		if turn.problem != "" {
			_put_note(t, .Trouble, "\n[what it changed cannot be told: %s]", turn.problem)
		} else {
			turn.after = strings.clone(t.snapshot.tree)
			turn.changes, job.changes = job.changes, nil
			for line in job.unknown do _put_note(t, .Note, "[not covered by the snapshot: %s]", _clone_visible(line, context.temp_allocator))
			_delete_all(turn.uncovered)
			turn.uncovered, job.unknown = job.unknown, nil
		}
		_close_turn(t)
		return
	}
	turn.photographed = true
	if turn.problem != "" {
		_put_note(t, .Note, "[no snapshot: %s. This turn cannot be reviewed or undone]", turn.problem)
	} else {
		turn.root, turn.before = strings.clone(t.snapshot.root), strings.clone(t.snapshot.tree)
		for path, why in t.snapshot.uncovered {
			if why != IGNORED do _put_note(t, .Note, "[not covered by the snapshot: %s, %s]", _clone_visible(path, context.temp_allocator), why)
		}
	}
	_advance(t)
}
