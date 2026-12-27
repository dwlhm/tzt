package project

// Asynchronous project file finder (:find) and content search (:grep).

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "tzt:disk"
import "tzt:editor"
import "tzt:jobs"
import "tzt:rope"

@(private)
BINARY_PEEK :: 4096

@(private)
Mode :: enum {
	Find,
	Grep,
	Pick,
}

@(private)
Grep_Entry :: struct {
	rel:      string,
	line_num: int, // 1-based
	original: string,
	identity: disk.Identity,
}

@(private)
Project_State :: struct {
	root:    string,
	mode:    Mode,
	entries: [dynamic]Grep_Entry,
}

@(private)
Job :: struct {
	e:         ^editor.Editor,
	mode:      Mode,
	root:      string,
	query:     string,
	output:    [dynamic]u8,
	files:     [dynamic]string,
	entries:   [dynamic]Grep_Entry,
	count:     int,
	problem:   string,
	ticket:    u64,
	cancelled: bool,
}

add :: proc(e: ^editor.Editor) {
	editor.add_command(e, "find", {run = find_cmd})
	editor.add_command(e, "grep", {run = grep_cmd})
	editor.add_command(e, "pick", {run = pick_cmd})
}

@(private)
find_cmd :: proc(e: ^editor.Editor, _: rawptr, arguments: string, _: bool) {
	_start(e, .Find, strings.trim_space(arguments))
}

@(private)
grep_cmd :: proc(e: ^editor.Editor, _: rawptr, arguments: string, _: bool) {
	_start(e, .Grep, strings.trim_space(arguments))
}

@(private)
pick_cmd :: proc(e: ^editor.Editor, _: rawptr, arguments: string, _: bool) {
	_start(e, .Pick, strings.trim_space(arguments))
}

@(private)
follow :: proc(state: rawptr, _: string, line: string, _: int) -> editor.Follow_Target {
	s := (^Project_State)(state)
	if s == nil || line == "" do return {}
	rel := line
	target_line := -1
	if s.mode == .Grep {
		parsed_rel, parsed_line, _, ok := _parse_grep_line(line)
		if !ok do return {}
		rel, target_line = parsed_rel, parsed_line
	}
	if rel == "" do return {}
	path, err := filepath.join({s.root, rel}, context.temp_allocator)
	if err != .None do return {}
	return {path = path, line = target_line}
}

@(private)
_parse_grep_line :: proc(line: string) -> (rel: string, line_idx: int, text: string, ok: bool) {
	for i := 0; i < len(line); i += 1 {
		if line[i] != ':' do continue
		j := i + 1
		for j < len(line) && line[j] >= '0' && line[j] <= '9' do j += 1
		if j > i + 1 && j + 1 < len(line) && line[j] == ':' && line[j + 1] == ' ' {
			n, parsed := strconv.parse_int(line[i + 1:j], 10)
			if parsed && n >= 1 do return line[:i], n - 1, line[j + 2:], true
		}
	}
	return "", -1, "", false
}

@(private)
forget :: proc(state: rawptr) {
	if state == nil do return
	s := (^Project_State)(state)
	delete(s.root)
	_free_entries(&s.entries)
	free(s)
}

@(private)
_free_entries :: proc(entries: ^[dynamic]Grep_Entry) {
	for e in entries {
		delete(e.rel)
		delete(e.original)
	}
	delete(entries^)
}

@(private)
_start :: proc(e: ^editor.Editor, mode: Mode, query: string) {
	if e.hold.active {
		editor.fail(e, "Busy")
		return
	}
	if mode == .Grep && query == "" {
		editor.fail(e, "Usage: :grep <pattern>")
		return
	}
	root, err := os.get_working_directory(context.allocator)
	if err != nil {
		editor.fail(e, "Cannot get working directory")
		return
	}
	job := new(Job)
	job.e = e
	job.mode = mode
	job.root = root
	job.query = strings.clone(query)
	job.ticket = editor.hold(e, &job.cancelled)
	editor.say(e, "Searching %s (Esc cancels)", query if query != "" else ".")
	jobs.start(&e.jobs, job, _work, _done)
}

@(private)
_work :: proc(data: rawptr) {
	job := (^Job)(data)
	files := make([dynamic]string)
	defer {
		for f in files do delete(f)
		delete(files)
	}
	_walk(job, "", &files)
	if sync.atomic_load(&job.cancelled) || job.problem != "" do return
	slice.sort(files[:])

	if job.mode == .Pick {
		job.files = files
		job.count = len(files)
		files = {}
		return
	}

	ignore_case := !_has_upper(job.query)
	if job.mode == .Find {
		for rel in files {
			if sync.atomic_load(&job.cancelled) do return
			if !_contains_query(rel, job.query, ignore_case) do continue
			_append_result(job, rel)
		}
		return
	}

	for rel in files {
		if sync.atomic_load(&job.cancelled) do return
		_scan_file(job, rel, ignore_case)
	}
}

@(private)
_done :: proc(data: rawptr) {
	job := (^Job)(data)
	e := job.e
	defer {
		delete(job.root)
		delete(job.query)
		delete(job.output)
		for f in job.files do delete(f)
		delete(job.files)
		_free_entries(&job.entries)
		delete(job.problem)
		free(job)
	}
	if !editor.unhold(e, job.ticket) || sync.atomic_load(&job.cancelled) do return
	if job.problem != "" {
		editor.fail(e, "%s", job.problem)
		return
	}
	if job.count == 0 {
		if job.query != "" {
			editor.fail(e, "No matches for %s", job.query)
		} else {
			editor.fail(e, "No files found")
		}
		return
	}
	if job.mode == .Pick {
		picker := new_clone(Picker_State{
			root  = strings.clone(job.root),
			files = job.files,
		})
		job.files = {}
		editor.ask(e, "pick> ", picker, _pick_submit, nil, _pick_change, _pick_nav, _pick_close)
		if job.query != "" {
			append(&e.prompt.text, ..transmute([]u8)job.query)
		}
		_pick_change(e, picker, job.query)
		return
	}
	state := new_clone(Project_State{
		root    = strings.clone(job.root),
		mode    = job.mode,
		entries = job.entries,
	})
	job.entries = {}
	buf_name := "[find]" if job.mode == .Find else "[grep]"
	src := editor.Source{forget = forget, follow = follow}
	if job.mode == .Grep do src.save = _save_grep
	if editor.new_scratch(e, buf_name, src, state, job.output[:]) != nil {
		editor.say(e, "%d %s", job.count, "files" if job.mode == .Find else "matches")
	}
}

@(private)
_save_grep :: proc(s: ^editor.Save) -> editor.Save_Status {
	st := (^Project_State)(s.state)
	if st == nil || st.mode != .Grep {
		s.message = strings.clone("Nothing to save")
		return .Failed
	}
	n := rope.length(s.text)
	raw := make([]u8, n, context.temp_allocator)
	text := string(rope.read(s.text, 0, raw))

	Line_Change :: struct {
		entry_idx: int,
		rel:       string,
		line_num:  int,
		old_text:  string,
		new_text:  string,
	}
	changes := make([dynamic]Line_Change, context.temp_allocator)
	for line in strings.split_lines(text, context.temp_allocator) {
		rel, line_idx, content, ok := _parse_grep_line(line)
		if !ok do continue
		line_num := line_idx + 1
		for e, idx in st.entries {
			if e.rel == rel && e.line_num == line_num {
				if content != e.original {
					append(&changes, Line_Change{idx, e.rel, line_num, e.original, content})
				}
				break
			}
		}
	}
	if len(changes) == 0 {
		s.message = strings.clone("No changes")
		return .Saved
	}

	plan_b := strings.builder_make(context.temp_allocator)
	for ch, i in changes {
		if i > 0 do strings.write_byte(&plan_b, '\n')
		fmt.sbprintf(&plan_b, "%s:%d: %s -> %s", ch.rel, ch.line_num, ch.old_text, ch.new_text)
	}
	plan := strings.to_string(plan_b)
	if s.agreed != plan {
		s.plan = strings.clone(plan)
		return .Needs_Consent
	}

	// Group changes by relative file path.
	by_file := make(map[string][dynamic]Line_Change, context.temp_allocator)
	for ch in changes {
		if ch.rel not_in by_file do by_file[ch.rel] = make([dynamic]Line_Change, context.temp_allocator)
		append(&by_file[ch.rel], ch)
	}
	files_updated := 0
	for rel, list in by_file {
		full := fmt.tprintf("%s/%s", strings.trim_suffix(st.root, "/"), rel)
		info, looked := disk.look(full)
		if !looked {
			s.message = fmt.aprintf("%s: disappeared", rel)
			return .Failed
		}
		if !s.force && disk.identity(info) != st.entries[list[0].entry_idx].identity {
			s.message = fmt.aprintf("%s changed outside editor (:w! forces)", rel)
			return .Failed
		}
		data, err := os.read_entire_file(full, context.temp_allocator)
		if err != nil {
			s.message = fmt.aprintf("Failed reading %s", rel)
			return .Failed
		}
		out := strings.builder_make(context.temp_allocator)
		rest := string(data)
		line_num := 1
		for len(rest) > 0 {
			nl := strings.index_byte(rest, '\n')
			seg := rest if nl < 0 else rest[:nl]
			has_cr := len(seg) > 0 && seg[len(seg) - 1] == '\r'
			body := seg[:len(seg) - 1] if has_cr else seg
			replaced := body
			for ch in list do if ch.line_num == line_num {
				replaced = ch.new_text
				break
			}
			strings.write_string(&out, replaced)
			if has_cr do strings.write_byte(&out, '\r')
			if nl >= 0 {
				strings.write_byte(&out, '\n')
				rest = rest[nl + 1:]
			} else {
				break
			}
			line_num += 1
		}
		if err_msg := disk.atomic_write(full, out.buf[:], "grep"); err_msg != "" {
			s.message = err_msg
			return .Failed
		}
		new_info, _ := disk.look(full)
		new_id := disk.identity(new_info)
		for ch in list {
			delete(st.entries[ch.entry_idx].original)
			st.entries[ch.entry_idx].original = strings.clone(ch.new_text)
			st.entries[ch.entry_idx].identity = new_id
		}
		files_updated += 1
	}
	s.message = fmt.aprintf("Updated %d lines in %d files", len(changes), files_updated)
	return .Saved
}

@(private)
_walk :: proc(job: ^Job, dir_rel: string, files: ^[dynamic]string) {
	if sync.atomic_load(&job.cancelled) do return
	subdirs := make([dynamic]string)
	defer {
		for d in subdirs do delete(d)
		delete(subdirs)
	}
	{
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		full_dir := job.root if dir_rel == "" else fmt.tprintf("%s/%s", strings.trim_suffix(job.root, "/"), dir_rel)
		dir := posix.opendir(disk.c_path(full_dir))
		if dir == nil {
			if dir_rel == "" do job.problem = disk.problem(job.root)
			return
		}
		defer posix.closedir(dir)

		for {
			if sync.atomic_load(&job.cancelled) do return
			posix.errno(posix.Errno(0))
			entry := posix.readdir(dir)
			if entry == nil do break
			name := string(cstring(&entry.d_name[0]))
			if _skip_dir(name) do continue
			rel := name if dir_rel == "" else fmt.tprintf("%s/%s", dir_rel, name)
			full := fmt.tprintf("%s/%s", strings.trim_suffix(full_dir, "/"), name)
			info, ok := disk.look(full)
			if !ok do continue
			if posix.S_ISDIR(info.st_mode) {
				append(&subdirs, strings.clone(rel))
			} else if posix.S_ISREG(info.st_mode) {
				append(files, strings.clone(rel))
			}
		}
	}
	for sub in subdirs {
		if sync.atomic_load(&job.cancelled) do return
		_walk(job, sub, files)
	}
}

@(private)
_skip_dir :: proc(name: string) -> bool {
	switch name {
	case ".", "..", ".git", "build", "node_modules", ".ruff_cache":
		return true
	}
	return false
}

@(private)
_scan_file :: proc(job: ^Job, rel: string, ignore_case: bool) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	full := fmt.tprintf("%s/%s", strings.trim_suffix(job.root, "/"), rel)
	fd := posix.open(disk.c_path(full), {.NONBLOCK, .CLOEXEC})
	if fd < 0 do return
	defer posix.close(fd)

	info: posix.stat_t
	if posix.fstat(fd, &info) != .OK || !posix.S_ISREG(info.st_mode) || info.st_size <= 0 do return

	peek: [BINARY_PEEK]u8 = ---
	peek_len := _read_some(job, fd, peek[:])
	if peek_len <= 0 do return
	for b in peek[:peek_len] do if b == 0 do return

	total := int(info.st_size)
	buf := make([]u8, max(total, peek_len))
	defer delete(buf)
	copy(buf[:peek_len], peek[:peek_len])

	pos := peek_len
	for pos < len(buf) {
		n := _read_some(job, fd, buf[pos:])
		if n <= 0 do break
		pos += n
	}

	content := string(buf[:pos])
	line_num := 1
	for len(content) > 0 {
		if sync.atomic_load(&job.cancelled) do return
		nl := strings.index_byte(content, '\n')
		line := content if nl < 0 else content[:nl]
		if len(line) > 0 && line[len(line) - 1] == '\r' do line = line[:len(line) - 1]
		if _contains_query(line, job.query, ignore_case) {
			_append_result(job, fmt.tprintf("%s:%d: %s", rel, line_num, line))
			append(&job.entries, Grep_Entry{
				rel      = strings.clone(rel),
				line_num = line_num,
				original = strings.clone(line),
				identity = disk.identity(info),
			})
		}
		if nl < 0 do break
		content = content[nl + 1:]
		line_num += 1
	}
}

@(private)
_read_some :: proc(job: ^Job, fd: posix.FD, dst: []u8) -> int {
	for {
		if sync.atomic_load(&job.cancelled) do return -1
		n := posix.read(fd, raw_data(dst), uint(len(dst)))
		if n < 0 && posix.errno() == .EINTR do continue
		return n
	}
}

@(private)
_append_result :: proc(job: ^Job, line: string) {
	if job.count > 0 do append(&job.output, '\n')
	append(&job.output, ..transmute([]u8)line)
	job.count += 1
}

@(private)
_has_upper :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		if s[i] >= 'A' && s[i] <= 'Z' do return true
	}
	return false
}

@(private)
_contains_query :: proc(haystack, needle: string, ignore_case: bool) -> bool {
	if needle == "" do return true
	if !ignore_case do return strings.contains(haystack, needle)
	if len(needle) > len(haystack) do return false
	for i := 0; i + len(needle) <= len(haystack); i += 1 {
		matched := true
		for j in 0 ..< len(needle) {
			a, b := haystack[i + j], needle[j]
			if a >= 'A' && a <= 'Z' do a += 'a' - 'A'
			if b >= 'A' && b <= 'Z' do b += 'a' - 'A'
			if a != b {
				matched = false
				break
			}
		}
		if matched do return true
	}
	return false
}

@(private)
Picker_State :: struct {
	root:  string,
	files: [dynamic]string,
}

@(private)
Scored :: struct {
	path:  string,
	score: int,
}

@(private)
_fuzzy_score :: proc(path, query: string, ignore_case: bool) -> (score: int, ok: bool) {
	if query == "" do return 0, true
	qi := 0
	prev_match := -2
	for pi := 0; pi < len(path) && qi < len(query); pi += 1 {
		a, b := path[pi], query[qi]
		if ignore_case {
			if a >= 'A' && a <= 'Z' do a += 'a' - 'A'
			if b >= 'A' && b <= 'Z' do b += 'a' - 'A'
		}
		if a == b {
			score += 10
			if pi == prev_match + 1 do score += 15
			if pi == 0 || path[pi - 1] == '/' || path[pi - 1] == '_' || path[pi - 1] == '-' do score += 12
			prev_match = pi
			qi += 1
		}
	}
	if qi < len(query) do return 0, false
	return score * 100 - len(path), true
}

@(private)
_pick_change :: proc(e: ^editor.Editor, data: rawptr, query: string) {
	p := (^Picker_State)(data)
	q := strings.trim_space(query)
	ignore_case := !_has_upper(q)
	scored := make([dynamic]Scored, context.temp_allocator)
	for f in p.files {
		if s, ok := _fuzzy_score(f, q, ignore_case); ok {
			append(&scored, Scored{f, s})
		}
	}
	slice.sort_by(scored[:], proc(a, b: Scored) -> bool {
		if a.score != b.score do return a.score > b.score
		return a.path < b.path
	})
	limit := min(len(scored), 50)
	items := make([]string, limit, context.temp_allocator)
	for i in 0 ..< limit do items[i] = scored[i].path
	editor.popup_show(e, .Bottom, items, 0, 12)
}

@(private)
_pick_nav :: proc(e: ^editor.Editor, _: rawptr, delta: int) -> bool {
	editor.popup_move(e, delta)
	return true
}

@(private)
_pick_submit :: proc(e: ^editor.Editor, data: rawptr, _: string) {
	p := (^Picker_State)(data)
	selected, ok := editor.popup_selected(e)
	if !ok do return
	path, err := filepath.join({p.root, selected}, context.temp_allocator)
	if err != .None do return
	editor.open(e, path)
}

@(private)
_pick_close :: proc(e: ^editor.Editor, data: rawptr) {
	editor.popup_close(e)
	p := (^Picker_State)(data)
	if p == nil do return
	for f in p.files do delete(f)
	delete(p.files)
	delete(p.root)
	free(p)
}
