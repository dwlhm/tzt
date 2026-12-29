package git

// Who last changed each line, as a read-only buffer. It is about the text in the
// editor, also when that is not saved.

import "core:fmt"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:time"
import "core:unicode/utf8"
import "tzt:editor"
import "tzt:jobs"
import "tzt:layout"
import "tzt:rope"

@(private)
BLAME_HEADER_LINES :: 1

@(private)
AUTHOR_WIDTH :: 16

@(private)
Blame_Job :: struct {
	e:         ^editor.Editor,
	path:      string,
	text:      ^rope.Node,
	line:      int, // of the cursor
	modified:  bool,
	state:     ^State,
	bytes:     string,
	problem:   string,
	ticket:    u64,
	cancelled: bool,
}

@(private)
_cmd_blame :: proc(e: ^editor.Editor, _: rawptr, _: string, _: bool) {
	d := e.current
	if !_is_local(d) {
		editor.fail(e, "Not a file in a git repository")
		return
	}
	if rope.length(d.text) == 0 {
		editor.fail(e, "%s is empty: there is no line to blame", filepath.base(d.path))
		return
	}
	job := new(Blame_Job)
	job.e = e
	job.path = strings.clone(d.path)
	job.text = rope.retain(d.text)
	job.line = rope.line_of(d.text, d.view.cursor)
	job.modified = editor.modified(d)
	job.ticket = editor.hold(e, &job.cancelled)
	editor.say(e, "Asking git who changed %s (Esc cancels)", filepath.base(d.path))
	jobs.start(&e.jobs, job, _blame_work, _blame_done)
}

@(private)
_blame_work :: proc(data: rawptr) {
	job := (^Blame_Job)(data)
	if sync.atomic_load(&job.cancelled) do return
	repo, rel, found := _locate(job.path)
	if !found {
		job.problem = fmt.aprintf("%s is not in a git repository", filepath.base(job.path))
		return
	}
	state := new_clone(State{kind = .Blame, repo = strings.clone(repo), rel = strings.clone(rel)})
	raw := make([]u8, rope.length(job.text), context.temp_allocator)
	text := string(rope.read(job.text, 0, raw))
	job.bytes, job.problem = _blame(state, text, "  (with the unsaved changes)" if job.modified else "")
	if job.problem != "" {
		forget(state)
		return
	}
	job.state = state
}

@(private)
_blame_done :: proc(data: rawptr) {
	job := (^Blame_Job)(data)
	e := job.e
	defer {
		rope.release(&e.pool, job.text)
		if job.state != nil do forget(job.state)
		delete(job.path)
		delete(job.bytes)
		delete(job.problem)
		free(job)
	}
	if !editor.unhold(e, job.ticket) do return
	if job.problem != "" {
		editor.fail(e, "%s", job.problem)
		return
	}
	source: editor.Source
	for other in e.sources do if other.load == load do source = other
	uri := _scoped_uri("blame", job.state.repo, job.state.rel)
	state := job.state
	job.state = nil
	d := editor.new_scratch(e, uri, source, state, transmute([]u8)job.bytes, draft = editor.READOUT)
	if d == nil do return
	line := min(job.line + BLAME_HEADER_LINES, layout.last_line(d.text))
	editor.move(d, layout.text_start(editor.flow(e, d), line))
	editor.say(e, "git blame: %s", state.rel)
}

// _load_blame is for a blame buffer that is opened by its name or loaded again:
// it knows no document, so it is about the file on the disk, and says so.
@(private)
_load_blame :: proc(state: ^State, pool: ^rope.Pool) -> (text: ^rope.Node, msg: string, err: string) {
	bytes: string
	bytes, err = _blame(state, "", "  (as on the disk)")
	defer delete(bytes)
	if err != "" do return nil, "", err
	return rope.from_bytes(pool, transmute([]u8)bytes), fmt.aprintf("git blame: %s", state.rel), ""
}

// _blame writes a line for each of contents, or of the file on the disk when
// that is "", and keeps in state.targets what each commit calls the file.
@(private)
_blame :: proc(state: ^State, contents, about: string) -> (bytes: string, err: string) {
	args := make([dynamic]string, context.temp_allocator)
	append(&args, "-c", "core.quotePath=false", "blame", "--porcelain")
	if contents != "" do append(&args, "--contents", "-")
	append(&args, "--", state.rel)
	res := _run_git(state.repo, args[:], stdin_data = contents)
	defer _free_result(&res)
	if !res.ok || res.exit_code != 0 do return "", _git_error("blame", res)

	Commit :: struct {
		author, file: string,
		seconds:      i64, // as the author's clock showed it
	}
	commits := make(map[string]Commit, context.temp_allocator)
	b := strings.builder_make()
	fmt.sbprintf(&b, "# blame: %s%s  [Enter: commit, -: file]\n", state.rel, about)
	append(&state.targets, Diff_Target{line = -1})

	hash := ""
	line := 0
	rest := string(res.stdout)
	for row in strings.split_iterator(&rest, "\n") {
		if row == "" do continue
		if row[0] != '\t' {
			name, _, value := strings.partition(row, " ")
			commit := commits[hash]
			switch name {
			case "author":
				commit.author = value
			case "author-time":
				commit.seconds, _ = strconv.parse_i64(value, 10)
			case "author-tz":
				commit.seconds += _zone(value)
			case "filename":
				commit.file = value
			case:
				// "<hash> <line then> <line now> [<lines>]" begins every line.
				if len(name) >= 40 && value != "" && value[0] >= '0' && value[0] <= '9' do hash = name
				continue
			}
			commits[hash] = commit
			continue
		}
		commit := commits[hash]
		if _is_uncommitted(hash) {
			fmt.sbprintf(&b, "%s ", hash[:BLAME_HASH])
			_write_padded(&b, "not committed", AUTHOR_WIDTH)
			strings.write_string(&b, "           ")
			append(&state.targets, Diff_Target{line, strings.clone(state.rel)})
		} else {
			fmt.sbprintf(&b, "%s ", hash[:BLAME_HASH])
			_write_padded(&b, commit.author, AUTHOR_WIDTH)
			fmt.sbprintf(&b, " %s", _date(commit.seconds))
			append(&state.targets, Diff_Target{line, strings.clone(commit.file)})
		}
		fmt.sbprintf(&b, "  %s\n", strings.trim_suffix(row[1:], "\r"))
		line += 1
	}
	return strings.to_string(b), ""
}

// BLAME_HASH digits name a commit also in a large repository.
@(private)
BLAME_HASH :: 10

@(private)
_is_uncommitted :: proc(hash: string) -> bool {
	return strings.trim_left(hash, "0") == ""
}

@(private)
_date :: proc(seconds: i64) -> string {
	year, month, day := time.date(time.unix(seconds, 0))
	return fmt.tprintf("%04d-%02d-%02d", year, int(month), day)
}

// _zone returns the seconds in "+0530".
@(private)
_zone :: proc(zone: string) -> i64 {
	number, _ := strconv.parse_i64(zone, 10)
	return (number / 100 * 60 + number % 100) * 60
}

@(private)
_write_padded :: proc(b: ^strings.Builder, text: string, width: int) {
	left := width
	for char in text {
		if left == 0 do return
		strings.write_rune(b, char if char != utf8.RUNE_ERROR else '?')
		left -= 1
	}
	for _ in 0 ..< left do strings.write_byte(b, ' ')
}

// _follow_blame opens the commit of a line, under the name the file had there.
// A line that is in no commit yet leads to itself in the file.
@(private)
_follow_blame :: proc(state: ^State, line: string, line_number: int) -> editor.Follow_Target {
	file := fmt.tprintf("%s/%s", strings.trim_suffix(state.repo, "/"), state.rel)
	hash, ok := _commit_hash(line)
	if !ok do return {}
	known := line_number < len(state.targets)
	if _is_uncommitted(hash) do return {path = file, line = state.targets[line_number].line if known else -1}
	name := state.targets[line_number].file if known else ""
	return {path = _show_uri(state.repo, hash, name if name != "" else state.rel), line = -1}
}
