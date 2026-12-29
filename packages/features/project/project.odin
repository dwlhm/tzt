package project

// Search in the files of the project: by name (:find, :pick) and by what is in
// them (:grep). ripgrep does the looking, so all three see the same files and
// leave out what .gitignore names. Results come in while it runs.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "tzt:disk"
import "tzt:editor"
import "tzt:process"
import "tzt:rope"

// More lines than this are not a list to go through. ripgrep is stopped there
// and the person is told.
@(private)
MATCHES_MAX :: 10_000

// The same for names of files.
@(private)
FILES_MAX :: 100_000

// How much of what ripgrep complains about is kept.
@(private)
PROBLEM_MAX :: 4096

// SELECTION_MAX is the longest selection that is searched for.
@(private)
SELECTION_MAX :: 4096

@(private)
NOT_INSTALLED :: "rg (ripgrep) is not installed; get it with: brew install ripgrep, or nix profile install nixpkgs#ripgrep"

@(private)
Mode :: enum {
	Find,
	Grep,
	Pick,
}

@(private)
LIST_NAMES := [Mode]string {
	.Find = "[find]",
	.Grep = "[grep]",
	.Pick = "", // it is a prompt
}

Project :: struct {
	running: [dynamic]^Search, // those whose rg has not ended
}

@(private)
File :: struct {
	path:     string, // as rg names it, from the root
	identity: disk.Identity, // when its first match came in
}

// Match is one line of [grep]. The document shows it as "path:line: text".
@(private)
Match :: struct {
	file:  int, // in Search.files
	line:  int, // from 1
	start: int, // byte in the whole line where its first match starts
	text:  string,
	cut:   bool, // text is only a part of the line
}

// Search is one run of rg, and afterwards the state of the list it made.
@(private)
Search :: struct {
	e:         ^editor.Editor,
	project:   ^Project,
	mode:      Mode,
	query:     string,
	process:   ^process.Process, // nil once it has ended
	document:  ^editor.Document, // nil until there is a result; it owns this search then
	ticket:    u64, // for the keys held back until then
	cancelled: bool,
	dropped:   bool, // nobody wants the results any more
	stopped:   bool, // by the person, or at the limit
	full:      bool, // the limit was reached
	problem:   [dynamic]u8, // what rg said
	unnamed:   int, // files left out for a line break in their name
	too_long:  int, // lines left out

	// The thread of a save uses these, once searching is false.
	searching: bool, // atomic
	root:      string,
	files:     [dynamic]File,
	matches:   [dynamic]Match,
	names:     [dynamic]string, // for .Pick
	count:     int,
}

add :: proc(e: ^editor.Editor) -> ^Project {
	p := new(Project)
	editor.add_commands(e, p, COMMANDS)
	for mode in editor.COMMAND_MODES {
		editor.add_key(e, mode, "<C-p>", "pick", "", "pick a file of the project")
		editor.add_key(e, mode, "g/", "command-line", "grep ", "search in all files")
		// A block is not one text to look for.
		if mode == editor.VISUAL_BLOCK do continue
		editor.add_key(e, mode, "g*", "grep-word", "", "search in all files for this word or selection", jump = true)
	}
	return p
}

@(private)
COMMANDS :: editor.Commands {
	{"find: list the files with a text in their name: find <text> -- <path or glob>", find_cmd},
	{"grep: search in all files: grep <expression> -- <path or glob>", grep_cmd},
	{"grep-word: search in all files for the word at the cursor, or the selection", grep_word_cmd},
	{"pick: pick a file of the project", pick_cmd},
}

// remove must run before the editor is destroyed.
remove :: proc(p: ^Project) {
	for len(p.running) > 0 {
		s := p.running[0]
		_abandon(s)
		if s.document == nil do _free_search(s)
	}
	delete(p.running)
	free(p)
}

@(private)
find_cmd :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	_find_files((^Project)(data), e, .Find, arguments)
}

@(private)
pick_cmd :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	_find_files((^Project)(data), e, .Pick, arguments)
}

@(private)
_find_files :: proc(p: ^Project, e: ^editor.Editor, mode: Mode, arguments: string) {
	query, places := _split_places(arguments, query_needed = false)
	_start(p, e, mode, query, places)
}

@(private)
grep_cmd :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	query, places := _split_places(arguments, query_needed = true)
	if query == "" {
		editor.fail(e, "Usage: :grep <expression> [-- <path or glob>...]")
		return
	}
	_start((^Project)(data), e, .Grep, query, places)
}

@(private)
grep_word_cmd :: proc(e: ^editor.Editor, data: rawptr, _: string, _: bool) {
	d := e.current
	text: string
	if selection := d.view.selection; selection[1] > selection[0] {
		if selection[1] - selection[0] > SELECTION_MAX {
			editor.fail(e, "The selection is too long to search for")
			return
		}
		buf := make([]u8, selection[1] - selection[0], context.temp_allocator)
		text = strings.trim_suffix(string(rope.read(d.text, selection[0], buf)), "\n")
		text = strings.trim_suffix(text, "\r")
		if strings.contains(text, "\n") {
			editor.fail(e, "A search is for part of one line; the selection has more")
			return
		}
	} else {
		text = editor.word_at_cursor(d)
	}
	if text == "" {
		editor.fail(e, "No word under the cursor")
		return
	}
	_start((^Project)(data), e, .Grep, text, "", literal = true)
}

// _split_places takes "query -- places" apart at the last " --", so a query
// with that in it is written with one more at the end.
@(private)
_split_places :: proc(arguments: string, query_needed: bool) -> (query, places: string) {
	text := strings.trim_space(arguments)
	if strings.has_suffix(text, " --") do return strings.trim_space(text[:len(text) - 3]), ""
	if !query_needed && strings.has_prefix(text, "-- ") do return "", text[3:]
	at := strings.last_index(text, " -- ")
	if at < 0 do return text, ""
	return strings.trim_space(text[:at]), text[at + 4:]
}

// _arguments makes the command line of rg. What the person typed is never an
// option of it, and there is no shell that could read something into it.
@(private)
_arguments :: proc(mode: Mode, query, places: string, literal: bool) -> []string {
	argv := make([dynamic]string, context.temp_allocator)
	// No config file: it could change the output. Hidden files belong to the
	// project, and .gitignore counts outside of git too.
	append(&argv, "rg", "--no-config", "--hidden", "--no-require-git", "--sort=path")
	if mode == .Grep {
		append(&argv, "--json", "--line-number", "--smart-case", "--crlf")
		if literal do append(&argv, "--fixed-strings")
		append(&argv, fmt.tprintf("--regexp=%s", query))
	} else {
		append(&argv, "--files", "--null")
	}
	paths := make([dynamic]string, context.temp_allocator)
	for place in strings.fields(places, context.temp_allocator) {
		if strings.contains_any(place, "*?[{!") do append(&argv, fmt.tprintf("--glob=%s", place))
		else do append(&paths, place)
	}
	// .git is a directory, or a file in a worktree, and no .gitignore names it.
	// The last glob wins, so it is left out whatever the others say.
	append(&argv, "--glob=!.git", "--")
	if len(paths) == 0 do append(&paths, ".")
	append(&argv, ..paths[:])
	return argv[:]
}

@(private)
_start :: proc(p: ^Project, e: ^editor.Editor, mode: Mode, query, places: string, literal := false) {
	if e.hold.active {
		editor.fail(e, "Busy")
		return
	}
	// The keys wait until the list is there, so nobody can edit it meanwhile.
	if d := editor.find_document(e, LIST_NAMES[mode]); d != nil && editor.modified(d) {
		editor.fail(e, "%s has unsaved changes: save or undo them first, or :bd! it", d.path)
		return
	}
	root, err := os.get_working_directory(context.allocator)
	if err != nil {
		editor.fail(e, "Cannot get working directory")
		return
	}
	// Only one search at a time: the new one replaces what still runs.
	for old in p.running {
		old.dropped = true
		process.stop(old.process)
	}
	s := new(Search)
	s.e, s.project, s.mode = e, p, mode
	s.root, s.query = root, strings.clone(query)
	s.searching = true
	s.process = process.start(&e.jobs, _arguments(mode, query, places, literal), root, {
		data   = s,
		ended  = _ended,
		reader = _reader(mode, root, query),
	})
	process.close_input(s.process)
	append(&p.running, s)
	s.ticket = editor.hold(e, &s.cancelled, proc(data: rawptr) {
		s := (^Search)(data)
		s.dropped = true
		process.stop(s.process)
	}, s)
	editor.say(e, "Searching %s (Esc cancels)", query if query != "" else ".")
}

// _received takes in what rg found since the last time.
@(private)
_received :: proc(p: ^process.Process, data, message: rawptr) {
	s, b := (^Search)(data), (^Batch)(message)
	defer _free_batch(b)
	append(&s.problem, ..b.problem[:min(len(b.problem), PROBLEM_MAX - len(s.problem))])
	if s.dropped do return
	append(&s.files, ..b.files[:])
	append(&s.matches, ..b.matches[:])
	append(&s.names, ..b.names[:])
	// They belong to the search now.
	clear(&b.files)
	clear(&b.matches)
	clear(&b.names)
	s.count += b.count
	s.unnamed += b.unnamed
	s.too_long += b.too_long
	if b.full {
		s.full, s.stopped = true, true
		process.stop(p)
	}
	if b.count == 0 || s.mode == .Pick do return
	e := s.e
	if s.document != nil do editor.append_text(e, s.document, strings.to_string(b.text))
	else if !_show(s, b.text.buf[:]) do return
	if e.current == s.document do editor.say(e, "Searching %s: %d so far (Esc stops)", s.query if s.query != "" else ".", s.count)
}

// _show makes the list with its first results. It returns false when it cannot
// be shown; the search is gone then.
@(private)
_show :: proc(s: ^Search, text: []u8) -> bool {
	e := s.e
	editor.unhold(e, s.ticket)
	source := editor.Source {
		forget      = forget,
		follow      = follow,
		stop        = stop,
		dismissable = true,
		list        = true,
	}
	if s.mode == .Grep do source.save = save // edited, it replaces what was found
	d := editor.new_scratch(e, LIST_NAMES[s.mode], source, s, text, draft = 0 if s.mode == .Grep else editor.READOUT)
	if d == nil do return false
	s.document = d
	return true
}

@(private)
_ended :: proc(_: ^process.Process, data: rawptr, end: process.End) {
	s := (^Search)(data)
	e := s.e
	s.process = nil
	_not_running(s)
	sync.atomic_store(&s.searching, false)
	if s.document != nil {
		if !s.dropped do _report(s, _problem(s, end))
		return
	}
	defer _free_search(s)
	if !editor.unhold(e, s.ticket) || s.dropped do return
	problem := _problem(s, end)
	switch {
	case s.count > 0:
		_pick(s)
	case problem != "":
		editor.fail(e, "%s", problem)
	case s.unnamed + s.too_long > 0:
		editor.fail(e, "Nothing that can be shown%s", _left_out(s))
	case s.query != "":
		editor.fail(e, "No matches for %s", s.query)
	case:
		editor.fail(e, "No files found")
	}
}

@(private)
_report :: proc(s: ^Search, problem: string) {
	e := s.e
	found := fmt.tprintf("%d files", s.count)
	if s.mode == .Grep do found = fmt.tprintf("%d matches in %d files", s.count, len(s.files))
	left_out := _left_out(s)
	switch {
	case problem != "":
		editor.fail(e, "%s%s; %s", found, left_out, problem)
	case s.full:
		editor.say(e, "Stopped at the limit: %s%s. Search in fewer places with -- <path or glob>", found, left_out)
	case s.stopped:
		editor.say(e, "Stopped: %s%s so far", found, left_out)
	case left_out != "" || e.current == s.document:
		editor.say(e, "%s%s", found, left_out)
	}
}

@(private)
_left_out :: proc(s: ^Search) -> string {
	b := strings.builder_make(context.temp_allocator)
	if s.unnamed > 0 do fmt.sbprintf(&b, " (not shown: %d with a line break in the file name)", s.unnamed)
	if s.too_long > 0 do fmt.sbprintf(&b, " (not shown: %d lines that are too long)", s.too_long)
	return strings.to_string(b)
}

// _problem returns what went wrong, on one line, or "".
@(private)
_problem :: proc(s: ^Search, end: process.End) -> string {
	RG_FAILED :: 2 // 1 is: nothing found
	switch end.how {
	case .Not_Started:
		if end.problem == fmt.tprintf("rg: %s", posix.strerror(.ENOENT)) do return NOT_INSTALLED
		return end.problem
	case .Killed:
		return "" if s.stopped else fmt.tprintf("rg was ended by signal %d", end.code)
	case .Exited:
		if s.stopped || end.code < RG_FAILED do return ""
	}
	words := make([dynamic]string, context.temp_allocator)
	for word in strings.fields(string(s.problem[:]), context.temp_allocator) {
		if strings.trim(word, "^") != "" do append(&words, word) // those only point at a column
	}
	if len(words) == 0 do return fmt.tprintf("rg failed with exit code %d", end.code)
	return strings.join(words[:], " ", context.temp_allocator)
}

// stop ends the search on Esc. What it found stays.
@(private)
stop :: proc(state: rawptr) -> bool {
	s := (^Search)(state)
	if s.process == nil || s.stopped do return false
	s.stopped = true
	process.stop(s.process)
	editor.say(s.e, "Stopping")
	return true
}

@(private)
forget :: proc(state: rawptr) {
	s := (^Search)(state)
	if s == nil do return
	if s.process != nil do _abandon(s)
	_free_search(s)
}

// _abandon ends rg without waiting to hear of it.
@(private)
_abandon :: proc(s: ^Search) {
	process.abandon(s.process)
	s.process = nil
	_not_running(s)
}

@(private)
_not_running :: proc(s: ^Search) {
	for other, i in s.project.running do if other == s {
		unordered_remove(&s.project.running, i)
		return
	}
}

@(private)
_free_search :: proc(s: ^Search) {
	delete(s.query)
	delete(s.problem)
	delete(s.root)
	_free_files(&s.files)
	_free_matches(&s.matches)
	_free_names(&s.names)
	free(s)
}

@(private)
follow :: proc(state: rawptr, _: string, line: string, _: int) -> editor.Follow_Target {
	s := (^Search)(state)
	path, target := line, -1
	column: Maybe(int)
	if s.mode == .Grep do path, target, column = _place(s, line)
	if path == "" do return {}
	return {path = _full_path(s.root, path), line = target, column = column}
}

// _place returns the file and line (from 0) that a line of [grep] names, or
// "", and where its match starts if it is a result. A path may itself look
// like "a:3: b", so one that is a result goes first.
@(private)
_place :: proc(s: ^Search, line: string) -> (path: string, target: int, column: Maybe(int)) {
	target = -1
	at := 0
	for {
		place := _next_place(line, at) or_break
		for m in s.matches do if m.line == place.line && s.files[m.file].path == place.path do return place.path, place.line - 1, m.start
		if path == "" do path, target = place.path, place.line - 1
		at = place.next
	}
	return
}

@(private)
Place :: struct {
	path: string,
	line: int, // from 1
	text: string,
	next: int, // where in the line to look for another one
}

// _next_place reads "path:line: text" with the colon after path at from or
// later. An empty text may be missing together with its space.
@(private)
_next_place :: proc(line: string, from: int) -> (place: Place, ok: bool) {
	for i in max(from, 1) ..< len(line) {
		if line[i] != ':' do continue
		end := i + 1
		for end < len(line) && line[end] >= '0' && line[end] <= '9' do end += 1
		if end == i + 1 || end == len(line) || line[end] != ':' do continue
		if end + 1 < len(line) && line[end + 1] != ' ' do continue
		number := strconv.parse_int(line[i + 1:end], 10) or_continue
		if number < 1 do continue
		return {line[:i], number, line[min(end + 2, len(line)):], i + 1}, true
	}
	return
}

@(private)
_full_path :: proc(root, path: string) -> string {
	if filepath.is_abs(path) do return path
	return fmt.tprintf("%s/%s", strings.trim_suffix(root, "/"), path)
}

// _real_file is the file that path leads to, so that a change goes through a
// link and does not replace it.
@(private)
_real_file :: proc(root, path: string) -> string {
	full := _full_path(root, path)
	return disk.real_path(full) or_else full
}
