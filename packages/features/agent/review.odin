package agent

// What a turn changed, as a document: hunks and files that are deleted there
// are taken back when it is saved. :agent-undo is the same with all of them.
//
// Both know the files before the turn and after it. A part is only taken back
// where the file on the disk still is as the agent left it, so what anybody did
// since is never lost; otherwise all is refused before anything is written.
// What is replaced or removed goes to tzt's trash first.

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:unicode/utf8"
import "tzt:diff"
import "tzt:disk"
import "tzt:editor"
import "tzt:jobs"
import "tzt:rope"

@(private)
REVIEW_LAYER :: "agent-review"

// COLOR_MAX is the longest review that gets colors.
@(private)
COLOR_MAX :: 1024 * 1024

// COLOR_LINES is how many lines get colors. It is done anew for each key, and
// very short lines take the time, not their bytes.
@(private)
COLOR_LINES :: 100_000

// Review is the state of the document. All in it is in its arena.
@(private)
Review :: struct {
	arena:   virtual.Arena,
	talk:    u64, // the document of the conversation
	agent:   string,
	turn:    int,
	undo:    bool, // all is taken back, whatever the text says
	root:    string,
	title:   string,
	text:    string, // as it was shown first
	rows:    []Review_Row,
	files:   []Review_File,
	saved:   []string,
	unknown: []string,
	company: bool,
	blocked: bool, // atomic: an agent is at work
}

@(private)
Review_Row :: struct {
	start, end: int, // in Review.text
	file, line: int, // -1: none
}

@(private)
Review_File :: struct {
	change:        Change,
	before, after: []u8,
	hunks:         []diff.Hunk,
	whole:         bool, // it can only be taken back at once
	header:        string,
	parts:         []Part,
}

@(private)
Part :: struct {
	key:         u64, // the same whenever the turn is looked at
	text:        string,
	first, last: int, // the hunks [first, last) of the file
	mode:        bool, // it is the change of the mode
	taken:       bool,
}

@(private)
Review_Job :: struct {
	a:         ^Agent,
	review:    ^Review,
	changes:   []Change, // of the turn, in the arena
	taken:     []u64,
	problem:   string,
	ticket:    u64,
	cancelled: bool,
}

@(private)
_cmd_review :: proc(_: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	_open_review((^Agent)(data), arguments, undo = false)
}

@(private)
_cmd_undo :: proc(_: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	_open_review((^Agent)(data), arguments, undo = true)
}

@(private)
_open_review :: proc(a: ^Agent, arguments: string, undo: bool) {
	e := a.e
	t := _talk_here(a)
	if t == nil {
		editor.fail(e, "No agent did anything yet")
		return
	}
	turn: ^Turn
	if wanted := strings.trim_space(arguments); wanted != "" {
		number, ok := strconv.parse_int(wanted, 10)
		if !ok || number < 1 || number > len(t.turns) {
			editor.fail(e, "%s has no turn %s", t.name, wanted)
			return
		}
		turn = t.turns[number - 1]
	} else {
		for other in t.turns do if other.phase == .Over && !other.undone && len(other.changes) > 0 do turn = other
		if turn == nil && len(t.turns) > 0 do turn = t.turns[len(t.turns) - 1]
	}
	switch {
	case turn == nil:
		editor.fail(e, "%s did nothing yet", t.name)
		return
	case turn.phase != .Over:
		editor.fail(e, "Turn %d is not over yet", turn.number)
		return
	case turn.undone:
		editor.fail(e, "Turn %d is taken back already", turn.number)
		return
	case len(turn.changes) == 0:
		if turn.problem != "" do editor.fail(e, "Turn %d cannot be reviewed or undone: %s", turn.number, turn.problem)
		else do editor.fail(e, "Turn %d changed no files", turn.number)
		return
	case undo && _working(a):
		editor.fail(e, "An agent is at work; what it does could not be told apart")
		return
	}
	r := new(Review)
	arena := virtual.arena_allocator(&r.arena)
	r.talk, r.turn, r.undo, r.company = t.document, turn.number, undo, turn.company
	r.agent, r.root = strings.clone(t.name, arena), strings.clone(turn.root, arena)
	r.saved = _clone_all(turn.saved[:], arena)
	r.unknown = _clone_all(turn.uncovered, arena)
	r.blocked = _working(a)
	job := new(Review_Job)
	job.a, job.review = a, r
	job.changes = slice.clone(turn.changes, arena)
	for &change in job.changes {
		change.path = strings.clone(change.path, arena)
		change.before.oid, change.after.oid = strings.clone(change.before.oid, arena), strings.clone(change.after.oid, arena)
	}
	job.taken = slice.clone(turn.taken[:], arena)
	job.ticket = editor.hold(e, &job.cancelled)
	jobs.start(&e.jobs, job, proc(data: rawptr) {
		job := (^Review_Job)(data)
		job.problem = _load_review(job.review, job.changes, job.taken)
	}, _review_loaded)
}

@(private)
_clone_all :: proc(list: []string, allocator := context.allocator) -> []string {
	copied := make([]string, len(list), allocator)
	for text, i in list do copied[i] = strings.clone(text, allocator)
	return copied
}

@(private)
_forget_review :: proc(state: rawptr) {
	r := (^Review)(state)
	virtual.arena_destroy(&r.arena)
	free(r)
}

@(private)
_review_loaded :: proc(data: rawptr) {
	job := (^Review_Job)(data)
	defer {
		delete(job.problem)
		free(job)
	}
	e, r := job.a.e, job.review
	if !editor.unhold(e, job.ticket) {
		_forget_review(r)
		return
	}
	if job.problem != "" {
		editor.fail(e, "%s", job.problem)
		_forget_review(r)
		return
	}
	r.blocked = _working(job.a)
	kind := "undo" if r.undo else "review"
	d := editor.new_scratch(e, fmt.tprintf("%s%s/%s/%d", SCHEME, r.agent, kind, r.turn), {
		save = _save_review, forget = _forget_review, follow = _follow_review, dismissable = true,
		parent = proc(state: rawptr, _: string) -> string {return (^Review)(state).root},
	}, r, transmute([]u8)r.text)
	if d == nil do return
	_color_review(e, d)
	if r.undo do editor.save(e)
	else do editor.say(e, "Delete what is to be taken back, then :w")
}

@(private)
_review_of :: proc(d: ^editor.Document) -> ^Review {
	return (^Review)(d.source_state) if d.source.save == _save_review else nil
}

@(private)
_block_reviews :: proc(a: ^Agent) {
	working := _working(a)
	for d in a.e.documents do if r := _review_of(d); r != nil do sync.atomic_store(&r.blocked, working)
}

// _taking_back tells whether a review is being saved.
@(private)
_taking_back :: proc(a: ^Agent) -> bool {
	for d in a.e.documents do if d.saving && _review_of(d) != nil do return true
	return false
}

// _note_taken remembers with the turn what a review has taken back.
@(private)
_note_taken :: proc(a: ^Agent, r: ^Review) {
	for t in a.talks do if t.document == r.talk {
		turn := t.turns[r.turn - 1]
		all := true
		for file in r.files do for part in file.parts {
			if !part.taken do all = false
			else if !slice.contains(turn.taken[:], part.key) do append(&turn.taken, part.key)
		}
		turn.undone = all
	}
}

@(private)
_color_review :: proc(e: ^editor.Editor, d: ^editor.Document) {
	if rope.length(d.text) > COLOR_MAX {
		editor.clear_spans(d, REVIEW_LAYER)
		return
	}
	text := string(rope.read(d.text, 0, make([]u8, rope.length(d.text), context.temp_allocator)))
	spans := make([dynamic]editor.Span, context.temp_allocator)
	start, count := 0, 0
	for line in strings.split_iterator(&text, "\n") {
		if count == COLOR_LINES do break
		count += 1
		if line != "" do switch line[0] {
		case '=': append(&spans, editor.Span{start, start + len(line), e.theme.keyword})
		case '@': append(&spans, editor.Span{start, start + len(line), e.theme.function})
		case '+': append(&spans, editor.Span{start, start + len(line), e.theme.string_lit})
		case '-': append(&spans, editor.Span{start, start + len(line), e.theme.diag_error})
		}
		start += len(line) + 1
	}
	editor.set_spans(d, REVIEW_LAYER, d.version, spans[:])
}

// _follow_review goes to the place in the file. Lines above may be deleted, so
// the line is looked for from where it is on.
@(private)
_follow_review :: proc(state: rawptr, _, line: string, line_number: int) -> editor.Follow_Target {
	r := (^Review)(state)
	for row in r.rows[min(line_number, len(r.rows)):] {
		if row.file < 0 || !strings.has_prefix(r.text[row.start:row.end], line) do continue
		return {path = _full(r.root, r.files[row.file].change.path), line = row.line}
	}
	return {line = -1}
}

@(private)
_full :: proc(root, path: string) -> string {
	return fmt.tprintf("%s/%s", strings.trim_suffix(root, "/"), path)
}

// _load_review reads what the turn changed and writes the text of the review.
@(private)
_load_review :: proc(r: ^Review, changes: []Change, taken: []u64) -> (problem: string) {
	arena := virtual.arena_allocator(&r.arena)
	oids := make([dynamic]string, context.temp_allocator)
	for change in changes {
		if change.before.oid != "" do append(&oids, change.before.oid)
		if change.after.oid != "" do append(&oids, change.after.oid)
	}
	contents: [][]u8
	contents, problem = _read_objects(r.root, oids[:])
	if problem != "" do return

	r.files = make([]Review_File, len(changes), arena)
	r.title = fmt.aprintf(
		"%s, turn %d: %d %s. %s\n", r.agent, r.turn, len(changes), "file" if len(changes) == 1 else "files",
		":w takes all of this back" if r.undo else "Hunks and files that are deleted here are taken back by :w",
		allocator = arena,
	)
	text := strings.builder_make(arena)
	rows := make([dynamic]Review_Row, arena)
	strings.write_string(&text, r.title)
	append(&rows, Review_Row{0, len(r.title) - 1, -1, 0})
	next := 0
	for change, i in changes {
		file := &r.files[i]
		file.change = change
		if change.before.oid != "" {
			file.before = slice.clone(contents[next], arena)
			next += 1
		}
		if change.after.oid != "" {
			file.after = slice.clone(contents[next], arena)
			next += 1
		}
		_make_parts(r, file, i, taken, &text, &rows)
	}
	r.text, r.rows = strings.to_string(text), rows[:]
	return
}

@(private)
_make_parts :: proc(r: ^Review, file: ^Review_File, index: int, taken: []u64, text: ^strings.Builder, rows: ^[dynamic]Review_Row) {
	arena := virtual.arena_allocator(&r.arena)
	before, after := file.change.before, file.change.after
	what := "created" if before.oid == "" else "deleted" if after.oid == "" else "changed"
	file.header = fmt.aprintf("=== %d. %s %s ===\n", index + 1, what, _clone_visible(file.change.path, context.temp_allocator), allocator = arena)
	parts := make([dynamic]Part, arena)
	body := strings.builder_make(arena)

	pool: rope.Pool
	rope.pool_init(&pool)
	defer rope.pool_destroy(&pool)
	old, new := rope.from_bytes(&pool, file.before), rope.from_bytes(&pool, file.after)
	defer {
		rope.release(&pool, old)
		rope.release(&pool, new)
	}
	link := _is_link(before.mode) || _is_link(after.mode)
	shown := !link && len(file.before) + len(file.after) <= DIFF_MAX && _is_text(file.before) && _is_text(file.after)
	diff_rows: []diff.Row
	if shown && before.oid != after.oid {
		file.hunks = diff.compare(old, new, arena)
		diff_rows = diff.unified(&body, old, new, file.hunks, context.temp_allocator)
	}
	file.whole = what != "changed" || !shown
	if !file.whole && before.oid != after.oid {
		// What cannot be put together again from its hunks is only taken back
		// as a whole, such as a line break at the end.
		again, ok := _without_hunks(file, file.after, file.hunks)
		file.whole = !ok || string(again) != string(file.before)
	}

	mode_line := ""
	if what == "changed" && !link && _mode_bits(before.mode) != _mode_bits(after.mode) {
		mode_line = fmt.aprintf("[mode %o before, %o after]\n", transmute(u16)_mode_bits(before.mode), transmute(u16)_mode_bits(after.mode), allocator = arena)
	}
	whole := strings.builder_make(arena)
	if file.whole {
		strings.write_string(&whole, mode_line)
		switch {
		case link:
			_describe(&whole, "before", before, file.before)
			_describe(&whole, "after", after, file.after)
		case !shown:
			fmt.sbprintf(&whole, "[not shown as text: %d bytes before, %d after]\n", len(file.before), len(file.after))
		case len(file.hunks) == 0 && what == "changed":
			strings.write_string(&whole, "[only the line break at the end differs]\n")
		case len(file.hunks) == 0:
			strings.write_string(&whole, "[empty file]\n")
		}
		if len(body.buf) > 0 && diff.final_break_differs(old, new) && what == "changed" do strings.write_string(&whole, "[can only be taken back as a whole]\n")
		strings.write_bytes(&whole, body.buf[:])
		append(&parts, Part{text = strings.to_string(whole), last = len(file.hunks)})
	} else {
		if mode_line != "" do append(&parts, Part{text = mode_line, mode = true})
		block, first := -1, 0
		for row, i in diff_rows {
			if row.kind != .Hunk do continue
			end := len(body.buf)
			for later in diff_rows[i + 1:] do if later.kind == .Hunk {
				end = later.start
				break
			}
			for first < len(file.hunks) && file.hunks[first].new_start < row.line do first += 1
			if block >= 0 do parts[block].last = first
			block = len(parts)
			append(&parts, Part{text = string(body.buf[row.start:end]), first = first, last = len(file.hunks)})
		}
	}

	head_written := false
	for &part, i in parts {
		part.key = u64(index) << 32 | u64(i)
		if slice.contains(taken, part.key) {
			part.taken = true
			continue
		}
		if !head_written {
			head_written = true
			strings.write_byte(text, '\n')
			append(rows, Review_Row{len(text.buf) - 1, len(text.buf) - 1, -1, 0})
			append(rows, Review_Row{len(text.buf), len(text.buf) + len(file.header) - 1, index if after.oid != "" else -1, 0})
			strings.write_string(text, file.header)
		}
		_add_rows(rows, part, index if after.oid != "" else -1, len(text.buf))
		strings.write_string(text, part.text)
	}
	file.parts = parts[:]
}

// _add_rows tells which line of the file each line of part is about.
@(private)
_add_rows :: proc(rows: ^[dynamic]Review_Row, part: Part, file, start: int) {
	at, line := start, 0
	rest := part.text
	for shown in strings.split_iterator(&rest, "\n") { // a "\r" is part of the line
		size := len(shown)
		if strings.has_prefix(shown, "@@ ") {
			plus := strings.index_byte(shown, '+')
			comma := strings.index_byte(shown[plus:], ',') if plus >= 0 else -1
			if comma > 0 do line = max(_number(shown[plus + 1:plus + comma]) - 1, 0)
			append(rows, Review_Row{at, at + size, file, line})
		} else {
			append(rows, Review_Row{at, at + size, file, line})
			if size > 0 && (shown[0] == ' ' || shown[0] == '+') do line += 1
		}
		at += size + 1
	}
}

@(private)
_describe :: proc(b: ^strings.Builder, when_: string, side: Side, content: []u8) {
	switch {
	case side.oid == "":
	case _is_link(side.mode): fmt.sbprintf(b, "[%s: a link to %s]\n", when_, _clone_visible(string(content), context.temp_allocator))
	case: fmt.sbprintf(b, "[%s: a file of %d bytes]\n", when_, len(content))
	}
}

@(private)
_is_text :: proc(content: []u8) -> bool {
	return !slice.contains(content, 0) && utf8.valid_string(string(content))
}

// _lines_of cuts content at its line breaks, as package diff counts lines.
@(private)
_lines_of :: proc(content: []u8) -> []string {
	if len(content) == 0 do return nil
	return strings.split(strings.trim_suffix(string(content), "\n") if content[len(content) - 1] == '\n' else string(content), "\n", context.temp_allocator)
}

// _without_hunks takes hunks of file out of now, which is file.after with
// other changes, or not. ok is false when one of those is at the same place or
// right beside it.
@(private)
_without_hunks :: proc(file: ^Review_File, now: []u8, hunks: []diff.Hunk) -> (result: []u8, ok: bool) {
	others: []diff.Hunk
	if string(now) != string(file.after) {
		pool: rope.Pool
		rope.pool_init(&pool)
		defer rope.pool_destroy(&pool)
		from, to := rope.from_bytes(&pool, file.after), rope.from_bytes(&pool, now)
		others = diff.compare(from, to, context.temp_allocator)
		rope.release(&pool, from)
		rope.release(&pool, to)
	}
	before, current := _lines_of(file.before), _lines_of(now)
	lines := make([dynamic]string, context.temp_allocator)
	at, moved, next := 0, 0, 0
	for hunk in hunks {
		for next < len(others) && others[next].old_end < hunk.new_start {
			moved += (others[next].new_end - others[next].new_start) - (others[next].old_end - others[next].old_start)
			next += 1
		}
		if next < len(others) && others[next].old_start <= hunk.new_end do return nil, false
		append(&lines, ..current[at:hunk.new_start + moved])
		append(&lines, ..before[hunk.old_start:hunk.old_end])
		at = hunk.new_end + moved
	}
	append(&lines, ..current[at:])
	b := strings.builder_make(context.temp_allocator)
	for line, i in lines {
		if i > 0 do strings.write_byte(&b, '\n')
		strings.write_string(&b, line)
	}
	if len(lines) > 0 && len(now) > 0 && now[len(now) - 1] == '\n' do strings.write_byte(&b, '\n')
	return b.buf[:], true
}

// Back is what is to be taken back of a file.
@(private)
Back :: struct {
	file:  ^Review_File,
	parts: [dynamic]^Part,
}

// _deleted_parts compares text with what the review showed. Everything that is
// left has to be as it was.
@(private)
_deleted_parts :: proc(r: ^Review, text: string) -> (backs: []Back, problem: string) {
	found := make([dynamic]Back, context.temp_allocator)
	whole := text if strings.has_suffix(text, "\n") else fmt.tprintf("%s\n", text)
	rest := whole
	accept :: proc(rest: ^string, block: string) -> bool {
		for strings.has_prefix(rest^, "\n") do rest^ = rest[1:]
		if !strings.has_prefix(rest^, block) do return false
		rest^ = rest[len(block):]
		return true
	}
	accept(&rest, r.title)
	for &file in r.files {
		back := Back{file = &file}
		back.parts.allocator = context.temp_allocator
		header := accept(&rest, file.header)
		for &part in file.parts {
			kept := accept(&rest, part.text)
			if kept && !header && !part.taken do return nil, fmt.aprintf("The line \"%s\" is gone, but not all below it", strings.trim_suffix(file.header, "\n"))
			if part.taken || kept && !r.undo do continue
			append(&back.parts, &part)
		}
		if len(back.parts) > 0 do append(&found, back)
	}
	accept(&rest, "")
	if rest != "" && !r.undo {
		line := strings.count(whole[:len(whole) - len(rest)], "\n") + 1
		return nil, fmt.aprintf("Line %d is not as it was: only whole hunks, from @@ on, and whole files can be deleted", line)
	}
	return found[:], ""
}

// Step is what happens to one file.
@(private)
Step :: struct {
	path:   string, // for people
	full:   string,
	there:  bool, // something is at full now, with this stamp
	stamp:  Stamp,
	remove: bool,
	rename: bool, // directories on the way get the spelling of full
	link:   bool,
	bytes:  []u8,
	mode:   posix.mode_t,
	what:   string,
}

// Present is what is on the disk now.
@(private)
Present :: struct {
	there, directory: bool,
	stamp:            Stamp,
	bytes:            []u8,
}

@(private)
_present :: proc(full: string) -> (p: Present, problem: string) {
	info, there := disk.look(full)
	if !there {
		if errno := posix.errno(); errno != .ENOENT && errno != .ENOTDIR do return p, string(posix.strerror(errno))
		return
	}
	p.there, p.stamp = true, _stamp(info)
	switch {
	case posix.S_ISDIR(info.st_mode):
		p.directory = true
	case _is_link(info.st_mode):
		target, ok := _link_target(full)
		if !ok do return p, "it cannot be read"
		p.bytes = transmute([]u8)target
	case !posix.S_ISREG(info.st_mode):
		return p, "it is no file"
	case info.st_size > FILE_MAX:
		return p, "it is too large now"
	case:
		data, err := os.read_entire_file(full, context.temp_allocator)
		if err != nil do return p, fmt.tprintf("%v", err)
		p.bytes = data
	}
	return
}

@(private)
_is_side :: proc(p: Present, side: Side, content: []u8) -> bool {
	if side.oid == "" do return !p.there
	if !p.there || p.directory || _is_link(p.stamp.mode) != _is_link(side.mode) do return false
	if !_is_link(side.mode) && _mode_bits(p.stamp.mode) != _mode_bits(side.mode) do return false
	return string(p.bytes) == string(content)
}

// _plan_steps works out everything that is to be done, or why it cannot be.
@(private)
_plan_steps :: proc(r: ^Review, backs: []Back, unsaved: []string) -> (steps: []Step, problem: string) {
	planned := make([dynamic]Step, context.temp_allocator)
	pairs := _respelled(r)
	for back in backs {
		pair := pairs[back.file]
		if pair != nil {
			together := false
			for other in backs do together ||= other.file == pair
			if !together do return nil, fmt.aprintf(
				"%s is the same file as %s here: take back both or neither. Nothing was taken back",
				_clone_visible(back.file.change.path, context.temp_allocator), _clone_visible(pair.change.path, context.temp_allocator),
			)
		}
		step, needed, why := _plan_step(r, back, backs, unsaved, pair != nil)
		if why != "" do return nil, fmt.aprintf("%s %s. Nothing was taken back", _clone_visible(back.file.change.path, context.temp_allocator), why)
		if needed do append(&planned, step)
	}
	return planned[:], ""
}

// _respelled finds the files that the turn gave a name in other case. On a disk
// that takes both names for one, the "created" file is all there is of the
// "deleted" one, so each leads to the other here.
@(private)
_respelled :: proc(r: ^Review) -> map[^Review_File]^Review_File {
	pairs := make(map[^Review_File]^Review_File, context.temp_allocator)
	made := make(map[File_Id]^Review_File, context.temp_allocator)
	for &file in r.files do if file.change.before.oid == "" {
		if info, there := disk.look(_full(r.root, file.change.path)); there do made[_file_id(info)] = &file
	}
	for &file in r.files do if file.change.after.oid == "" {
		info, there := disk.look(_full(r.root, file.change.path))
		if !there do continue
		if other, same := made[_file_id(info)]; same do pairs[&file], pairs[other] = other, &file
	}
	return pairs
}

// _same_place tells whether directory leads to real without any link: they
// may be spelled differently then.
@(private)
_same_place :: proc(directory, real: string) -> bool {
	if real == directory do return true
	for i in 1 ..= len(directory) do if i == len(directory) || directory[i] == '/' {
		if info, there := disk.look(directory[:i]); there && _is_link(info.st_mode) do return false
	}
	return true
}

// _plan_step: with respelled there is another name for the file, see
// _respelled, and what has that one is taken back as well.
@(private)
_plan_step :: proc(r: ^Review, back: Back, backs: []Back, unsaved: []string, respelled: bool) -> (step: Step, needed: bool, why: string) {
	file := back.file
	change := file.change
	step.path, step.full = change.path, _full(r.root, change.path)
	directory := filepath.dir(step.full)
	// A file or link that takes the place of its directory goes first, so it is
	// as good as gone already.
	hidden := _makes_way(backs, change.path)
	if !hidden {
		if real, _, problem := _resolve(directory); problem == "" && !_same_place(directory, real) do return step, false, "is behind a link now"
	}
	for other in unsaved {
		if strings.has_prefix(other, "/") && _same_file(other, step.full) do return step, false, "has unsaved changes in the editor"
	}
	now, problem := Present{}, ""
	// The file goes to the trash under its new name first, and that step looks
	// at what is in it.
	step.rename = respelled && change.after.oid == ""
	if !hidden && !step.rename do now, problem = _present(step.full)
	if problem != "" do return step, false, fmt.tprintf("cannot be taken back: %s", problem)
	step.there, step.stamp = now.there, now.stamp

	if file.whole {
		if _is_side(now, change.before, file.before) do return step, false, ""
		clearing := now.directory && change.after.oid == "" && _empties(backs, change.path)
		if clearing do step.there = false
		else if !_is_side(now, change.after, file.after) do return step, false, "was changed since"
		step.remove = change.before.oid == ""
		step.link, step.bytes, step.mode = _is_link(change.before.mode), file.before, change.before.mode
		step.what = "created in that turn, goes to the trash" if step.remove else "deleted in that turn, comes back" if change.after.oid == "" else "all of it"
		return step, true, ""
	}

	if !now.there || now.directory || _is_link(now.stamp.mode) do return step, false, "is no file any more"
	step.bytes, step.mode = now.bytes, now.stamp.mode
	hunks := make([dynamic]diff.Hunk, context.temp_allocator)
	count := 0
	for part in back.parts {
		if !part.mode {
			append(&hunks, ..file.hunks[part.first:part.last])
			count += 1
			continue
		}
		if _mode_bits(now.stamp.mode) != _mode_bits(change.after.mode) && _mode_bits(now.stamp.mode) != _mode_bits(change.before.mode) {
			return step, false, "has another mode since"
		}
		step.mode = change.before.mode
	}
	if len(hunks) > 0 {
		if !_is_text(now.bytes) do return step, false, "is no text any more"
		ok: bool
		step.bytes, ok = _without_hunks(file, now.bytes, hunks[:])
		if !ok do return step, false, "was changed since, where the agent changed it"
	}
	step.what = fmt.tprintf("%d %s%s", count, "hunk" if count == 1 else "hunks", " and the mode" if _mode_bits(step.mode) != _mode_bits(now.stamp.mode) else "") if count > 0 else "the mode"
	return step, true, ""
}

// _empties tells whether something in the directory path is taken away.
@(private)
_empties :: proc(backs: []Back, path: string) -> bool {
	for back in backs do if back.file.change.before.oid == "" {
		if _, inside := _within(path, back.file.change.path); inside do return true
	}
	return false
}

// _makes_way tells whether something that is in the way to path is taken away.
@(private)
_makes_way :: proc(backs: []Back, path: string) -> bool {
	for back in backs do if back.file.change.before.oid == "" {
		if _, inside := _within(back.file.change.path, path); inside do return true
	}
	return false
}

@(private)
_save_review :: proc(s: ^editor.Save) -> editor.Save_Status {
	AT_WORK :: "An agent is at work. Once it is done this can be taken back"
	r := (^Review)(s.state)
	if sync.atomic_load(&r.blocked) {
		s.message = strings.clone(AT_WORK)
		return .Failed
	}
	text := string(rope.read(s.text, 0, make([]u8, rope.length(s.text), context.temp_allocator)))
	backs, problem := _deleted_parts(r, text)
	steps: []Step
	if problem == "" do steps, problem = _plan_steps(r, backs, s.unsaved)
	if problem != "" {
		s.message = problem
		return .Failed
	}
	if len(backs) == 0 {
		s.message = strings.clone("Nothing is deleted here, so nothing is taken back")
		return .Saved
	}
	trash := ""
	if len(steps) > 0 {
		plan := _describe_steps(r, steps)
		if plan != s.agreed {
			s.plan = strings.clone(plan)
			return .Needs_Consent
		}
		trash, problem = _carry_out(steps)
		if problem != "" {
			s.message = problem
			return .Failed
		}
	}
	for back in backs do for part in back.parts do part.taken = true
	if len(steps) == 0 do s.message = strings.clone("All of it is as it was before already")
	else do s.message = fmt.aprintf("Took back changes in %d %s; what was there is in %s", len(steps), "file" if len(steps) == 1 else "files", trash)
	if r.undo {
		s.fresh = rope.from_bytes(&s.pool, transmute([]u8)fmt.tprintf("%s, turn %d is taken back.\n", r.agent, r.turn))
		s.renewed = true
	}
	return .Saved
}

@(private)
_describe_steps :: proc(r: ^Review, steps: []Step) -> string {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "Take back what %s changed in turn %d, in these files?\n\n", r.agent, r.turn)
	for step in steps do fmt.sbprintf(&b, "  %s (%s)\n", _clone_visible(step.path, context.temp_allocator), step.what)
	if len(r.saved) > 0 {
		strings.write_string(&b, "\nThese were saved from tzt during that turn. Your own changes to them cannot be\ntold apart from those of the agent:\n")
		for path in r.saved do fmt.sbprintf(&b, "  %s\n", _clone_visible(path, context.temp_allocator))
	}
	if r.company do strings.write_string(&b, "\nAnother agent was at work during that turn. Its changes are among these.\n")
	if len(r.unknown) > 0 {
		strings.write_string(&b, "\nThe snapshot does not cover these, so they stay as they are:\n")
		for line in r.unknown do fmt.sbprintf(&b, "  %s\n", _clone_visible(line, context.temp_allocator))
	}
	fmt.sbprintf(&b, "\nIn %s. What is replaced or removed is kept in tzt's trash.\n", r.root)
	return strings.to_string(b)
}

// Past is one thing that was done, for taking it back.
@(private)
Past :: struct {
	full, kept: string, // kept "": nothing was at full; else that is in the trash
	renamed:    bool, // full is a directory that was spelled like kept
}

// _carry_out does all steps, or none: when one fails the earlier ones are
// taken back.
@(private)
_carry_out :: proc(steps: []Step) -> (trash, problem: string) {
	trash, problem = disk.trash_directory()
	if problem != "" do return
	journal := make([dynamic]Past, context.temp_allocator)
	problem = _do_steps(steps, trash, &journal)
	if problem != "" do problem = _take_back(journal[:], trash, problem)
	return
}

// _do_steps writes down in journal what it did. Removals come first, as a file
// may take the place of a directory.
@(private)
_do_steps :: proc(steps: []Step, trash: string, journal: ^[dynamic]Past) -> (problem: string) {
	aside :: proc(step: Step) -> bool {return step.remove || step.link || _is_link(step.stamp.mode)}
	kept := make([]string, len(steps), context.temp_allocator)
	for step, i in steps do if step.there {
		kept[i] = fmt.tprintf("%s/%d-%s", trash, i, filepath.base(step.full))
		if !_still(step) do return _changed_meanwhile(step)
		if aside(step) {
			if !_move(step.full, kept[i]) do return disk.problem(step.path)
			append(journal, Past{full = step.full, kept = kept[i]})
		} else if !disk.copy_exclusive(step.full, kept[i]) {
			return disk.problem(step.path)
		}
	}
	for step, i in steps {
		if step.remove do continue
		if step.there && !aside(step) {
			if !_still(step) do return _changed_meanwhile(step)
			append(journal, Past{full = step.full, kept = kept[i]})
		} else {
			directory := filepath.dir(step.full)
			if !_make_directories(directory) do return disk.problem(step.path)
			if real, _, why := _resolve(directory); why != "" || !_same_place(directory, real) do return _changed_meanwhile(step)
			if step.rename && !_respell(step, journal) do return disk.problem(step.path)
			_remove_empty(step.full)
			if _, there := disk.look(step.full); there do return _changed_meanwhile(step)
			append(journal, Past{full = step.full})
		}
		if step.link {
			target := disk.c_path(string(step.bytes))
			if posix.symlink(target, disk.c_path(step.full)) != .OK do return disk.problem(step.path)
			continue
		}
		if problem = disk.atomic_write(step.full, step.bytes, "agent"); problem != "" do return
		if posix.chmod(disk.c_path(step.full), _mode_bits(step.mode)) != .OK do return disk.problem(step.path)
	}
	return
}

// _respell gives the directories from the root to the file of step, which are
// there, the names that they have in its path.
@(private)
_respell :: proc(step: Step, journal: ^[dynamic]Past) -> bool {
	root := len(step.full) - len(step.path)
	for i in root ..< len(step.full) do if step.full[i] == '/' {
		real, _, problem := _resolve(step.full[:i])
		if problem != "" do return false
		if filepath.base(real) == filepath.base(step.full[:i]) do continue
		if posix.rename(disk.c_path(real), disk.c_path(step.full[:i])) != 0 do return false
		append(journal, Past{full = step.full[:i], kept = real, renamed = true})
	}
	return true
}

@(private)
_changed_meanwhile :: proc(step: Step) -> string {
	return fmt.aprintf("%s was changed just now", _clone_visible(step.path, context.temp_allocator))
}

@(private)
_still :: proc(step: Step) -> bool {
	info, there := disk.look(step.full)
	return there && _stamp(info) == step.stamp
}

// _take_back returns problem, and what could not be put back.
@(private)
_take_back :: proc(journal: []Past, trash, problem: string) -> string {
	b := strings.builder_make()
	fmt.sbprintf(&b, "%s. Nothing was taken back", problem)
	delete(problem)
	#reverse for past, i in journal {
		ok := true
		if past.renamed {
			ok = posix.rename(disk.c_path(past.full), disk.c_path(past.kept)) == 0
		} else {
			if _, there := disk.look(past.full); there do ok = _move(past.full, fmt.tprintf("%s/undone-%d", trash, i))
			if past.kept != "" do ok = ok && _move(past.kept, past.full)
		}
		if !ok do fmt.sbprintf(&b, "; %s could not be put back, see %s", past.full, trash)
	}
	return strings.to_string(b)
}

// _move never replaces anything. The trash may be on another disk.
@(private)
_move :: proc(from, to: string) -> bool {
	if disk.rename_exclusive(from, to) do return true
	if posix.errno() != .EXDEV do return false
	return disk.copy_exclusive(from, to) && posix.unlink(disk.c_path(from)) == .OK
}

@(private)
_make_directories :: proc(path: string) -> bool {
	err := os.make_directory_all(path)
	return err == nil || os.is_directory(path)
}

// _remove_empty removes the directory path if there is no file below it.
@(private)
_remove_empty :: proc(path: string) {
	info, there := disk.look(path)
	if !there || !posix.S_ISDIR(info.st_mode) do return
	entries, err := os.read_all_directory_by_path(path, context.temp_allocator)
	if err != nil do return
	for entry in entries do _remove_empty(fmt.tprintf("%s/%s", path, entry.name))
	posix.rmdir(disk.c_path(path)) // it stays when something is in it, and the caller looks
}
