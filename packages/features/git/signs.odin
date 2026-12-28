package git

// Signs next to the lines that differ from the git index, and the way from one
// change to the next. Git is only asked for the text in the index, and again
// when the index file changes; the buffer is compared here, also unsaved.

import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "tzt:diff"
import "tzt:disk"
import "tzt:editor"
import "tzt:jobs"
import "tzt:layout"
import "tzt:rope"
import "tzt:watch"

@(private)
SIGN_LAYER :: "git"

@(private)
TIMER_SIGNS :: "git-signs"

// SIGNS_MS is how long the text must be left alone before it is compared. It
// also keeps git out of the way of the first frame.
@(private)
SIGNS_MS :: 150

// COMPARE_MAX is the largest text that is compared while somebody types.
@(private)
COMPARE_MAX :: 16 * 1024 * 1024

Git :: struct {
	e:       ^editor.Editor,
	watcher: watch.Watcher, // of the index files
	tracks:  [dynamic]^Track,
}

@(private)
Standing :: enum {
	Unknown,
	Tracked,
	Outside, // not in a repository
	Untracked, // also when it is ignored
	Conflicted,
	Too_Large,
	Failed, // Findings.problem says why
}

// Findings is what is known about a file from git.
@(private)
Findings :: struct {
	standing:    Standing,
	problem:     string,
	index:       string, // the index file
	index_stamp: u64, // of it, before it was read
	head:        string, // the file that names the branch
	head_stamp:  u64,
	branch:      string, // or the start of the commit when there is none
	blob:       string, // names the text in the index
	base:        ^rope.Node, // that text
}

// Track is what is known about a document.
@(private)
Track :: struct {
	git:            ^Git, // nil: forgotten while a comparison runs, which then frees it
	document:       u64,
	path:           string,
	using findings: Findings,
	hunks:          []diff.Hunk,
	version:        u64, // of the text that hunks is for
	stale:          bool, // git has to be asked again
	busy:           bool, // a comparison runs
	jump:           int, // hunks to go on once it is done; 0: nobody waits
	ticket:         u64,
	cancelled:      bool,
}

@(private)
Compare_Job :: struct {
	e:              ^editor.Editor,
	track:          ^Track,
	path:           string,
	pool:           rope.Pool,
	text:           ^rope.Node,
	version:        u64,
	ask:            bool,
	using findings: Findings,
	older:          ^rope.Node, // the text in the index before this job
	hunks:          []diff.Hunk,
}

@(private)
_add_signs :: proc(e: ^editor.Editor) -> ^Git {
	g := new(Git)
	g.e = e
	Way :: struct {
		command, keys, help: string,
		run:                 proc(e: ^editor.Editor, data: rawptr, arguments: string, force: bool),
	}
	ways := [?]Way {
		{"hunk-next", "]h", "next change against the git index", proc(e: ^editor.Editor, data: rawptr, count: string, _: bool) {_go(e, (^Git)(data), count, 1)}},
		{"hunk-previous", "[h", "previous change against the git index", proc(e: ^editor.Editor, data: rawptr, count: string, _: bool) {_go(e, (^Git)(data), count, -1)}},
	}
	for way in ways {
		editor.add_command(e, way.command, {run = way.run, data = g, description = way.help})
		for mode in editor.COMMAND_MODES do editor.add_key(e, mode, way.keys, way.command, editor.COUNT, way.help, jump = true)
	}
	watch.init(&g.watcher, &e.jobs, g, _index_looked)
	editor.add_hook(e, {on_open = _text_changed, on_change = _text_changed, on_save = _text_saved, data = g})
	editor.add_hook(e, {data = g, on_close = proc(_: ^editor.Editor, data: rawptr, d: ^editor.Document) {
		if track := _track_of((^Git)(data), d); track != nil do _forget_track(track.git, track)
	}})
	return g
}

remove :: proc(g: ^Git) {
	watch.stop(&g.watcher)
	editor.cancel_timer(g.e, TIMER_SIGNS)
	for track in g.tracks do _free_track(track)
	delete(g.tracks)
	free(g)
}

@(private)
_free_findings :: proc(e: ^editor.Editor, f: ^Findings) {
	delete(f.problem)
	delete(f.index)
	delete(f.head)
	delete(f.branch)
	delete(f.blob)
	rope.release(&e.pool, f.base)
	f^ = {}
}

@(private)
_free_track :: proc(track: ^Track) {
	if track.git != nil {
		_free_findings(track.git.e, &track.findings)
		track.git = nil
	}
	if track.busy do return
	delete(track.hunks)
	delete(track.path)
	free(track)
}

@(private)
_is_local :: proc(d: ^editor.Document) -> bool {
	return filepath.is_abs(d.path) && d.source.margin == nil
}

// _follows_text: the standing can stay while the hunks change with the text.
@(private)
_follows_text :: proc(standing: Standing) -> bool {
	return standing == .Unknown || standing == .Tracked || standing == .Too_Large
}

@(private)
_is_current :: proc(track: ^Track, d: ^editor.Document) -> bool {
	return track.standing != .Unknown && !track.stale && (track.version == d.version || !_follows_text(track.standing))
}

@(private)
_text_changed :: proc(e: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	g := (^Git)(data)
	if !_is_local(d) do return
	if track := _track_of(g, d); track == nil || !_is_current(track, d) do _compare_soon(g)
}

@(private)
_text_saved :: proc(e: ^editor.Editor, data: rawptr, d: ^editor.Document) {
	g := (^Git)(data)
	switch track := _track_of(g, d); {
	case track == nil:
	case track.path != d.path:
		_forget_track(g, track)
		editor.clear_signs(d, SIGN_LAYER)
		editor.set_place(d, "")
	case track.standing == .Outside, track.standing == .Failed:
		// There may be a repository around it now, or git works again. For the
		// rest the index tells.
		track.stale = true
	}
	_text_changed(e, data, d)
}

@(private)
_forget_track :: proc(g: ^Git, track: ^Track) {
	for other, i in g.tracks do if other == track {
		unordered_remove(&g.tracks, i)
		break
	}
	_unwatch(g, track.index)
	_unwatch(g, track.head)
	_free_track(track)
}

// _unwatch is for a file that a track no longer needs; others still may.
@(private)
_unwatch :: proc(g: ^Git, path: string) {
	if path == "" do return
	for track in g.tracks do if track.index == path || track.head == path do return
	watch.remove(&g.watcher, path)
}

@(private)
_index_looked :: proc(data: rawptr, path: string, look: watch.Look) {
	g := (^Git)(data)
	now := disk.stamp(look.identity) if look.exists else 0
	for track in g.tracks {
		if track.index == path && track.index_stamp != now || track.head == path && track.head_stamp != now {
			track.stale = true
			_compare_soon(g)
		}
	}
}

@(private)
_compare_soon :: proc(g: ^Git) {
	editor.schedule_timer(g.e, TIMER_SIGNS, SIGNS_MS, proc(e: ^editor.Editor, data: rawptr) {
		g := (^Git)(data)
		for d in e.documents {
			if !_is_local(d) do continue
			track := _track_of(g, d)
			if track == nil do track = _begin_track(g, d)
			if !track.busy && !_is_current(track, d) do _start_compare(track, d)
		}
	}, g)
}

@(private)
_track_of :: proc(g: ^Git, d: ^editor.Document) -> (found: ^Track) {
	for track in g.tracks {
		if track.document == d.id do found = track
	}
	return
}

@(private)
_begin_track :: proc(g: ^Git, d: ^editor.Document) -> ^Track {
	track := new(Track)
	track.git, track.document, track.path = g, d.id, strings.clone(d.path)
	append(&g.tracks, track)
	return track
}

@(private)
_start_compare :: proc(track: ^Track, d: ^editor.Document) {
	e := track.git.e
	job := new(Compare_Job)
	job.e, job.track = e, track
	job.path = strings.clone(track.path)
	job.text, job.version = rope.retain(d.text), d.version
	job.ask = track.stale || track.standing == .Unknown
	job.standing = track.standing
	job.blob = strings.clone(track.blob)
	job.base = rope.retain(track.base)
	rope.pool_init(&job.pool)
	track.busy, track.stale = true, false
	jobs.start(&e.jobs, job, _compare_work, _compare_done)
}

@(private)
_compare_work :: proc(data: rawptr) {
	job := (^Compare_Job)(data)
	if job.ask do job.standing = _ask_git(job)
	if job.standing != .Tracked && job.standing != .Too_Large do return
	large := rope.length(job.text) > COMPARE_MAX || rope.length(job.base) > COMPARE_MAX
	job.standing = .Too_Large if large else .Tracked
	if !large do job.hunks = diff.compare(job.base, job.text)
}

// _ask_git finds out how the file stands in the index. The text there is only
// read when it is not the one of job.blob.
@(private)
_ask_git :: proc(job: ^Compare_Job) -> Standing {
	info: posix.stat_t
	if posix.stat(disk.c_path(job.path), &info) == .OK && !posix.S_ISREG(info.st_mode) do return .Outside
	repo, rel, found := _locate(job.path)
	if !found do return .Outside

	index, problem := _git_stdout(repo, "rev-parse", {"rev-parse", "--git-path", "index"})
	if problem != "" {
		job.problem = problem
		return .Failed
	}
	index = strings.trim_suffix(index, "\n")
	job.index = strings.clone(index) if filepath.is_abs(index) else strings.concatenate({strings.trim_suffix(repo, "/"), "/", index})
	if posix.stat(disk.c_path(job.index), &info) == .OK do job.index_stamp = disk.stamp(disk.identity(info))
	_ask_branch(job)

	listed: string
	listed, problem = _git_stdout(repo, "ls-files", {"--literal-pathspecs", "ls-files", "--stage", "-z", "--", rel})
	if problem != "" {
		job.problem = problem
		return .Failed
	}
	// "100644 <blob> <stage>\t<path>", once for each stage while in conflict.
	entry, _, _ := strings.partition(listed, "\x00")
	about, _, _ := strings.partition(entry, "\t")
	fields := strings.fields(about, context.temp_allocator)
	if len(fields) != 3 || !strings.has_prefix(fields[0], "100") do return .Untracked
	if fields[2] != "0" do return .Conflicted
	if fields[1] == job.blob do return .Tracked

	// With filters, so with the line breaks that the file has when checked out.
	res := _run_git(repo, {"cat-file", "--filters", strings.concatenate({"--path=", rel}, context.temp_allocator), fields[1]})
	defer _free_result(&res)
	if !res.ok || res.exit_code != 0 {
		job.problem = _git_error("cat-file", res)
		return .Failed
	}
	job.older = job.base // the owner's: only its thread may release it
	delete(job.blob)
	job.base = rope.from_bytes(&job.pool, res.stdout)
	job.blob = strings.clone(fields[1])
	return .Tracked
}

// _ask_branch reads HEAD, which is beside the index, also in a worktree. It is
// watched like the index: a new branch leaves that one alone.
@(private)
_ask_branch :: proc(job: ^Compare_Job) {
	HASH_SHOWN :: 7
	REF :: "ref: refs/heads/"
	job.head = strings.concatenate({filepath.dir(job.index), "/HEAD"})
	info: posix.stat_t
	if posix.stat(disk.c_path(job.head), &info) == .OK do job.head_stamp = disk.stamp(disk.identity(info))
	data, err := os.read_entire_file(job.head, context.temp_allocator)
	if err != nil do return // there is just no branch to show
	head := strings.trim_space(string(data))
	job.branch = strings.clone(head[len(REF):] if strings.has_prefix(head, REF) else head[:min(len(head), HASH_SHOWN)])
}

// _locate finds the repository a file is in and its path there. A link stands
// for the file it leads to. Both are valid until the thread's temporary memory
// is freed.
@(private)
_locate :: proc(path: string) -> (repo, rel: string, ok: bool) {
	real := disk.real_path(path) or_return
	repo = _find_repo_root(filepath.dir(real)) or_return
	return repo, real[len(strings.trim_suffix(repo, "/")) + 1:], true
}

@(private)
_free_compare :: proc(job: ^Compare_Job) {
	_free_findings(job.e, &job.findings)
	rope.release(&job.e.pool, job.older)
	rope.release(&job.e.pool, job.text)
	rope.pool_destroy(&job.pool)
	delete(job.hunks)
	delete(job.path)
	free(job)
}

@(private)
_compare_done :: proc(data: rawptr) {
	job := (^Compare_Job)(data)
	e, track := job.e, job.track
	defer _free_compare(job)
	track.busy = false
	if track.git == nil {
		if track.jump != 0 do editor.unhold(e, track.ticket)
		_free_track(track)
		return
	}
	d := editor.document_of_id(e, track.document)
	assert(d != nil, "git: a closed document is still tracked")

	if job.ask {
		track.findings, job.findings = job.findings, track.findings
		for path in ([?]string{track.index, track.head}) do if path != "" do watch.add(&track.git.watcher, path)
		_unwatch(track.git, job.index)
		_unwatch(track.git, job.head)
		editor.set_place(d, track.branch)
	} else {
		track.standing = job.standing
	}
	track.hunks, job.hunks = job.hunks, track.hunks
	track.version = job.version
	_show_signs(e, track, d)
	if track.jump != 0 && track.cancelled {
		track.jump = 0
		editor.unhold(e, track.ticket)
	}

	if track.jump == 0 {
		if !_is_current(track, d) do _compare_soon(track.git)
	} else if !_is_current(track, d) {
		_start_compare(track, d) // somebody waits, so at once
	} else {
		delta := track.jump
		track.jump = 0
		if editor.unhold(e, track.ticket) do _jump(e, track, d, delta)
	}
}

@(private)
_show_signs :: proc(e: ^editor.Editor, track: ^Track, d: ^editor.Document) {
	if track.standing != .Tracked {
		editor.clear_signs(d, SIGN_LAYER)
		return
	}
	signs := make([dynamic]editor.Sign, context.temp_allocator)
	for hunk in track.hunks {
		if hunk.new_start == hunk.new_end {
			// The line above what is gone; two such hunks can meet at the first line.
			line := _hunk_line(hunk)
			if len(signs) == 0 || signs[len(signs) - 1].line < line do append(&signs, editor.Sign{line, '-', e.theme.sign_delete})
			continue
		}
		sign := editor.Sign{0, '~', e.theme.sign_change}
		if hunk.old_start == hunk.old_end do sign = {0, '+', e.theme.sign_add}
		for line in hunk.new_start ..< hunk.new_end {
			sign.line = line
			append(&signs, sign)
		}
	}
	// Refused for an older text: the signs there are move along until the next.
	editor.set_signs(d, SIGN_LAYER, track.version, signs[:])
}

@(private)
_hunk_line :: proc(hunk: diff.Hunk) -> int {
	return hunk.new_start if hunk.new_end > hunk.new_start else max(hunk.new_start - 1, 0)
}

@(private)
_go :: proc(e: ^editor.Editor, g: ^Git, count: string, direction: int) {
	d := e.current
	if !_is_local(d) {
		editor.fail(e, "Not a file in a git repository")
		return
	}
	number, ok := strconv.parse_int(strings.trim_space(count), 10)
	if !ok do number = 1
	if number < 1 {
		editor.fail(e, "Not a number of changes: %s", count)
		return
	}
	track := _track_of(g, d)
	if track == nil do track = _begin_track(g, d)
	if !track.busy && _is_current(track, d) {
		_jump(e, track, d, direction * number)
		return
	}
	track.jump, track.cancelled = direction * number, false
	track.ticket = editor.hold(e, &track.cancelled)
	editor.say(e, "Comparing with git (Esc cancels)")
	if !track.busy do _start_compare(track, d)
}

@(private)
_jump :: proc(e: ^editor.Editor, track: ^Track, d: ^editor.Document, delta: int) {
	name := filepath.base(track.path)
	switch track.standing {
	case .Unknown, .Outside:
		editor.fail(e, "%s is not in a git repository", name)
		return
	case .Untracked:
		editor.fail(e, "%s is not tracked by git", name)
		return
	case .Conflicted:
		editor.fail(e, "%s has merge conflicts, so there is no single text to compare with", name)
		return
	case .Too_Large:
		editor.fail(e, "%s is too large to be compared", name)
		return
	case .Failed:
		editor.fail(e, "%s", track.problem)
		return
	case .Tracked:
	}
	if len(track.hunks) == 0 {
		editor.say(e, "%s: no changes against the git index", name)
		return
	}
	from := rope.line_of(d.text, d.view.cursor)
	left, to := abs(delta), -1
	for i in 0 ..< len(track.hunks) {
		line := _hunk_line(track.hunks[i if delta > 0 else len(track.hunks) - 1 - i])
		if delta > 0 && line <= from || delta < 0 && line >= from do continue
		to = line // with fewer than wanted, the last one there is
		left -= 1
		if left == 0 do break
	}
	if to < 0 {
		editor.fail(e, "No change %s this line", "below" if delta > 0 else "above")
		return
	}
	e.message.text = ""
	editor.move(d, layout.text_start(editor.flow(e, d), to))
}
