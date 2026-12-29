package git

// Git as first-class editable and navigable buffers under the git:// URI scheme.
// Status and branches are edited and saved with :w (with consent); diff, log,
// and show are navigable with Enter and - just like directory buffers.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "tzt:disk"
import "tzt:editor"
import "tzt:jobs"
import "tzt:rope"

SCHEME :: "git://"

@(private)
SPAN_LAYER :: "git"

@(private)
View_Kind :: enum {
	None,
	Status,
	Diff,
	Log,
	Show,
	Branches,
	Blame,
}

@(private)
Diff_Scope :: enum {
	Unstaged,
	Staged,
	Untracked,
}

@(private)
URI :: struct {
	kind:            View_Kind,
	scope:           Diff_Scope,
	repo, rel, hash: string,
}

@(private)
Diff_Target :: struct {
	line: int,    // 0-based line number, or -1
	file: string, // relative path inside repo, or ""
}

@(private)
Status_Entry :: struct {
	path:    string,
	section: Section,
	code:    u8,
	present: bool,
}

@(private)
Branch_Entry :: struct {
	name:    string,
	current: bool,
	present: bool,
}

@(private)
State :: struct {
	kind:           View_Kind,
	repo:           string,
	rel:            string, // optional file/directory scope relative to repo
	unborn:         bool,
	untracked_only: bool,
	status:         [dynamic]Status_Entry,
	branches:       [dynamic]Branch_Entry,
	targets:        [dynamic]Diff_Target,
}

add :: proc(e: ^editor.Editor) -> ^Git {
	append(&e.sources, editor.Source{
		load        = load,
		save        = save,
		forget      = forget,
		margin      = margin,
		follow      = follow,
		parent      = parent,
		dismissable = true,
	})
	editor.add_command(e, "Gdiff", {run = _cmd_diff, description = "changes against the git index, or --staged ones"})
	editor.add_command(e, "blame", {run = _cmd_blame, description = "who last changed each line of this text"})
	for spec in ([?]struct {
		kind:       View_Kind,
		name, help: string,
	} {
		{.Status, "git", "git status: stage, unstage, discard, commit"},
		{.Status, "G", "git status, short for :git"},
		{.Log, "Glog", "git history of this file, directory or repository"},
		{.Branches, "Gbranch", "git branches: switch, create, rename, delete"},
	}) {
		editor.add_command(e, spec.name, {run = _cmd_view, data = rawptr(uintptr(spec.kind)), description = spec.help})
	}
	for mode in editor.COMMAND_MODES {
		editor.add_key(e, mode, "gs", "git", "", "git status", jump = true)
		editor.add_key(e, mode, "gh", "Glog", "", "git log", jump = true)
	}
	editor.add_hook(e, {on_open = _on_doc, on_change = _on_doc})
	return _add_signs(e)
}

// _parse_entry_id parses a leading "/<digits>\t" hidden entry prefix.
@(private)
_parse_entry_id :: proc(line: []u8) -> (id, prefix_len: int, ok: bool) {
	if len(line) < 3 || line[0] != '/' do return 0, 0, false
	val := 0
	for i := 1; i < len(line); i += 1 {
		b := line[i]
		if b == '\t' {
			return val, i + 1, i > 1
		}
		if b < '0' || b > '9' do return 0, 0, false
		val = val * 10 + int(b - '0')
	}
	return 0, 0, false
}

// margin hides "/12\t" entry numbers in editable git buffers (status, branches).
@(private)
margin :: proc(line: []u8) -> int {
	_, prefix_len, ok := _parse_entry_id(line)
	return prefix_len if ok else 0
}

@(private)
forget :: proc(raw: rawptr) {
	if raw == nil do return
	s := (^State)(raw)
	delete(s.repo)
	delete(s.rel)
	for entry in s.status do delete(entry.path)
	delete(s.status)
	for entry in s.branches do delete(entry.name)
	delete(s.branches)
	for target in s.targets do delete(target.file)
	delete(s.targets)
	free(s)
}

@(private)
_parse_uri :: proc(path: string) -> (u: URI, ok: bool) {
	if !strings.has_prefix(path, SCHEME) do return {}, false
	rest := path[len(SCHEME):]
	switch {
	case strings.has_prefix(rest, "status/"):
		repo, _, rel := strings.partition(rest[len("status"):], "?")
		return {kind = .Status, repo = repo, rel = rel}, repo != ""
	case strings.has_prefix(rest, "log/"):
		repo, _, rel := strings.partition(rest[len("log"):], "?")
		return {kind = .Log, repo = repo, rel = rel}, repo != ""
	case strings.has_prefix(rest, "blame/"):
		repo, _, rel := strings.partition(rest[len("blame"):], "?")
		return {kind = .Blame, repo = repo, rel = rel}, repo != "" && rel != ""
	case strings.has_prefix(rest, "branches/"):
		return {kind = .Branches, repo = rest[len("branches"):]}, true
	case strings.has_prefix(rest, "show/"):
		after := rest[len("show/"):]
		slash := strings.index_byte(after, '/')
		if slash <= 0 do return {}, false
		repo, _, rel := strings.partition(after[slash:], "?")
		return {kind = .Show, hash = after[:slash], repo = repo, rel = rel}, repo != ""
	case strings.has_prefix(rest, "diff/"):
		after := rest[len("diff/"):]
		slash := strings.index_byte(after, '/')
		if slash <= 0 do return {}, false
		scope: Diff_Scope
		switch after[:slash] {
		case "unstaged":  scope = .Unstaged
		case "staged":    scope = .Staged
		case "untracked": scope = .Untracked
		case: return {}, false
		}
		repo, _, rel := strings.partition(after[slash:], "?")
		if repo == "" do return {}, false
		return {kind = .Diff, scope = scope, repo = repo, rel = rel}, true
	}
	return {}, false
}

@(private)
_scoped_uri :: proc(prefix, repo, rel: string) -> string {
	if rel == "" do return fmt.tprintf("git://%s%s", prefix, repo)
	return fmt.tprintf("git://%s%s?%s", prefix, repo, rel)
}

@(private)
_status_uri :: proc(repo: string, rel := "") -> string {
	return _scoped_uri("status", repo, rel)
}

@(private)
_log_uri :: proc(repo: string, rel := "") -> string {
	return _scoped_uri("log", repo, rel)
}

@(private)
_branches_uri :: proc(repo: string) -> string {
	return fmt.tprintf("git://branches%s", repo)
}

@(private)
_show_uri :: proc(repo, hash: string, rel := "") -> string {
	if rel == "" do return fmt.tprintf("git://show/%s%s", hash, repo)
	return fmt.tprintf("git://show/%s%s?%s", hash, repo, rel)
}

@(private)
_diff_uri :: proc(repo: string, scope: Diff_Scope, rel: string) -> string {
	scope_str := "unstaged"
	switch scope {
	case .Unstaged:  scope_str = "unstaged"
	case .Staged:    scope_str = "staged"
	case .Untracked: scope_str = "untracked"
	}
	if rel == "" do return fmt.tprintf("git://diff/%s%s", scope_str, repo)
	return fmt.tprintf("git://diff/%s%s?%s", scope_str, repo, rel)
}

@(private)
load :: proc(path: string, out: ^editor.Loaded) -> editor.Load_Status {
	u, ok := _parse_uri(path)
	if !ok do return .Not_Mine
	state := new(State)
	state.kind = u.kind
	state.repo = strings.clone(u.repo)
	state.rel = strings.clone(u.rel)
	msg: string
	err: string
	switch u.kind {
	case .None:
		forget(state)
		return .Not_Mine
	case .Status:
		out.text, msg, err = _load_status(state, &out.pool)
	case .Diff:
		out.text, msg, err = _load_diff(state, u.scope, u.rel, &out.pool)
	case .Log:
		out.text, msg, err = _load_log(state, &out.pool)
	case .Show:
		out.text, msg, err = _load_show(state, u.hash, &out.pool)
	case .Branches:
		out.text, msg, err = _load_branches(state, &out.pool)
	case .Blame:
		out.text, msg, err = _load_blame(state, &out.pool)
	}
	if err != "" {
		forget(state)
		out.message = err
		return .Failed
	}
	out.state = state
	out.draft = 0 if _is_editable(u.kind) else editor.READOUT
	out.message = msg
	return .Loaded
}

// _is_editable tells whether :w of a view does something in the repository.
@(private)
_is_editable :: proc(kind: View_Kind) -> bool {
	return kind == .Status || kind == .Branches
}

@(private)
save :: proc(s: ^editor.Save) -> editor.Save_Status {
	state := (^State)(s.state)
	if state == nil || !_is_editable(state.kind) {
		s.message = strings.clone("Cannot save this git view")
		return .Failed
	}
	raw := make([]u8, rope.length(s.text), context.temp_allocator)
	text := string(rope.read(s.text, 0, raw))

	status_steps: [dynamic]Status_Step
	branch_steps: [dynamic]Branch_Step
	count := 0
	plan, problem: string

	#partial switch state.kind {
	case .Status:
		status_steps, problem = _plan_status(state, text)
		if problem == "" {
			count = len(status_steps)
			if count > 0 do plan = _describe_status(status_steps[:])
		}
	case .Branches:
		branch_steps, problem = _plan_branches(state, text)
		if problem == "" {
			count = len(branch_steps)
			if count > 0 do plan = _describe_branches(branch_steps[:], s.force)
		}
	}
	if problem != "" {
		s.message = strings.clone(problem)
		return .Failed
	}
	if count > 0 {
		if plan != s.agreed {
			s.plan = plan
			return .Needs_Consent
		}
		delete(plan)
		for step in status_steps do if step.action == .Discard_Worktree || step.action == .Trash_Untracked {
			editor.note_written(s, fmt.tprintf("%s/%s", strings.trim_suffix(state.repo, "/"), step.path))
		}
		for step in branch_steps do if step.action == .Switch do editor.note_written(s, state.repo)
		exec_err := _execute_status(state, status_steps[:]) if state.kind == .Status else _execute_branches(state, branch_steps[:], s.force)
		if exec_err != "" {
			s.message = exec_err
			return .Failed
		}
	}
	msg, err: string
	if state.kind == .Status {
		s.fresh, msg, err = _load_status(state, &s.pool)
	} else {
		s.fresh, msg, err = _load_branches(state, &s.pool)
	}
	if err != "" {
		s.message = err
		return .Failed
	}
	s.renewed = true
	delete(msg)
	s.message = strings.clone("No git changes") if count == 0 else fmt.aprintf("git: %d action(s) applied", count)
	return .Saved
}

@(private)
follow :: proc(raw: rawptr, doc_path, line: string, line_number: int) -> editor.Follow_Target {
	state := (^State)(raw)
	if state == nil do return {}
	#partial switch state.kind {
	case .Status:
		return _follow_status(state, line, line_number)
	case .Diff, .Show:
		return _follow_diff(state, line_number)
	case .Log:
		return _follow_log(state, line)
	case .Branches:
		return {path = _status_uri(state.repo), line = -1}
	case .Blame:
		return _follow_blame(state, line, line_number)
	}
	return {}
}

@(private)
_parent_rel :: proc(rel: string) -> string {
	slash := strings.last_index_byte(rel, '/')
	return rel[:slash] if slash > 0 else ""
}

@(private)
parent :: proc(raw: rawptr, doc_path: string) -> string {
	state := (^State)(raw)
	if state == nil do return ""
	#partial switch state.kind {
	case .Status:
		if state.rel != "" do return _status_uri(state.repo, _parent_rel(state.rel))
		return state.repo
	case .Diff:
		return _status_uri(state.repo, state.rel)
	case .Log:
		if state.rel != "" do return _log_uri(state.repo, _parent_rel(state.rel))
		return _status_uri(state.repo)
	case .Branches:
		return _status_uri(state.repo)
	case .Show:
		return _log_uri(state.repo, state.rel)
	case .Blame:
		return fmt.tprintf("%s/%s", strings.trim_suffix(state.repo, "/"), state.rel)
	}
	return ""
}

// _find_repo_root walks up from start looking for a .git entry (dir or worktree file).
@(private)
_find_repo_root :: proc(start: string, allocator := context.temp_allocator) -> (string, bool) {
	dir := strings.trim_suffix(start, "/")
	if dir == "" do dir = "/"
	for {
		dot_git := fmt.tprintf("%s/.git", "" if dir == "/" else dir)
		if _, exists := disk.look(dot_git); exists {
			return strings.clone(dir, allocator), true
		}
		if dir == "/" do return "", false
		next := filepath.dir(dir)
		if next == dir do return "", false
		dir = next
	}
}

@(private)
_repo_and_scope_from_path :: proc(cur_path: string, allocator := context.temp_allocator) -> (repo, rel: string, ok: bool) {
	if u, is_git := _parse_uri(cur_path); is_git {
		return strings.clone(u.repo, allocator), strings.clone(u.rel, allocator), true
	}
	start := ""
	if cur_path != "" {
		info: posix.stat_t
		if posix.stat(disk.c_path(cur_path), &info) == .OK && posix.S_ISDIR(info.st_mode) {
			start = cur_path
		} else {
			start = filepath.dir(cur_path)
		}
	} else {
		cwd, err := os.get_working_directory(context.temp_allocator)
		if err != nil do return "", "", false
		start = cwd
	}
	repo, ok = _find_repo_root(start, allocator)
	if !ok do return "", "", false
	if cur_path != "" {
		cur := strings.trim_suffix(cur_path, "/")
		prefix := fmt.tprintf("%s/", strings.trim_suffix(repo, "/"))
		if strings.has_prefix(cur, prefix) {
			rel = strings.clone(cur[len(prefix):], allocator)
		}
	}
	return repo, rel, true
}

@(private)
Resolve_Job :: struct {
	e:         ^editor.Editor,
	cur_path:  string,
	kind:      View_Kind,
	scope:     Diff_Scope,
	repo, rel: string,
	found:     bool,
	ticket:    u64,
	cancelled: bool,
}

@(private)
_open_git_view :: proc(e: ^editor.Editor, kind: View_Kind, scope: Diff_Scope, repo, rel: string) {
	#partial switch kind {
	case .Status:   editor.open(e, _status_uri(repo, rel))
	case .Log:      editor.open(e, _log_uri(repo, rel))
	case .Branches: editor.open(e, _branches_uri(repo))
	case .Diff:     editor.open(e, _diff_uri(repo, scope, rel))
	}
}

@(private)
_start_git_view :: proc(e: ^editor.Editor, kind: View_Kind, scope: Diff_Scope) {
	if u, is_git := _parse_uri(e.current.path); is_git {
		_open_git_view(e, kind, scope, u.repo, u.rel)
		return
	}
	job := new(Resolve_Job)
	job.e = e
	job.cur_path = strings.clone(e.current.path)
	job.kind = kind
	job.scope = scope
	job.ticket = editor.hold(e, &job.cancelled)
	jobs.start(&e.jobs, job, _resolve_work, _resolve_done)
}

@(private)
_resolve_work :: proc(data: rawptr) {
	job := (^Resolve_Job)(data)
	if sync.atomic_load(&job.cancelled) do return
	job.repo, job.rel, job.found = _repo_and_scope_from_path(job.cur_path, context.allocator)
}

@(private)
_resolve_done :: proc(data: rawptr) {
	job := (^Resolve_Job)(data)
	e := job.e
	defer {
		delete(job.cur_path)
		delete(job.repo)
		delete(job.rel)
		free(job)
	}
	if !editor.unhold(e, job.ticket) || sync.atomic_load(&job.cancelled) do return
	if !job.found {
		editor.fail(e, "Not inside a git repository")
		return
	}
	_open_git_view(e, job.kind, job.scope, job.repo, job.rel)
}

@(private)
_cmd_view :: proc(e: ^editor.Editor, data: rawptr, _: string, _: bool) {
	_start_git_view(e, View_Kind(uintptr(data)), .Unstaged)
}

@(private)
_cmd_diff :: proc(e: ^editor.Editor, _: rawptr, arguments: string, _: bool) {
	arg := strings.trim_space(arguments)
	scope := Diff_Scope.Staged if arg == "--staged" || arg == "staged" else Diff_Scope.Unstaged
	_start_git_view(e, .Diff, scope)
}

@(private)
Git_Result :: disk.Process_Result

@(private)
_free_result :: proc(r: ^Git_Result) {
	disk.free_process_result(r)
}

@(private)
_run_git :: proc(repo: string, args: []string, read_only := true, stdin_data := "") -> Git_Result {
	argv := make([dynamic]string, 0, len(args) + 2, context.temp_allocator)
	append(&argv, "git")
	if read_only do append(&argv, "--no-optional-locks")
	for a in args do append(&argv, a)
	return disk.run_command(argv[:], repo, stdin_data)
}

@(private)
_git_stdout :: proc(repo, action: string, args: []string) -> (out: string, err: string) {
	res := _run_git(repo, args, read_only = true)
	defer _free_result(&res)
	if !res.ok || res.exit_code != 0 do return "", _git_error(action, res)
	return strings.clone(string(res.stdout), context.temp_allocator), ""
}

@(private)
_git_stdout_scoped :: proc(state: ^State, action: string, base: []string) -> (out: string, err: string) {
	if state.rel == "" do return _git_stdout(state.repo, action, base)
	args := make([dynamic]string, 0, len(base) + 2, context.temp_allocator)
	for a in base do append(&args, a)
	append(&args, "--", state.rel)
	return _git_stdout(state.repo, action, args[:])
}

@(private)
_git_error :: proc(action: string, res: Git_Result) -> string {
	msg := strings.trim_space(string(res.stderr))
	if msg == "" do msg = strings.trim_space(string(res.stdout))
	if msg == "" do return fmt.aprintf("git %s failed (exit %d)", action, res.exit_code)
	if nl := strings.index_byte(msg, '\n'); nl >= 0 do msg = msg[:nl]
	return fmt.aprintf("git %s: %s", action, msg)
}

// _on_doc attaches lightweight span highlighting exclusively to git:// buffers.
@(private)
_on_doc :: proc(e: ^editor.Editor, _: rawptr, d: ^editor.Document) {
	if d == nil || !strings.has_prefix(d.path, SCHEME) do return
	u, ok := _parse_uri(d.path)
	if !ok do return

	n := rope.length(d.text)
	if n == 0 {
		editor.clear_spans(d, SPAN_LAYER)
		return
	}
	raw := make([]u8, n, context.temp_allocator)
	text := string(rope.read(d.text, 0, raw))
	spans := make([dynamic]editor.Span, 0, 64, context.temp_allocator)
	t := &e.theme

	offset := 0
	for len(text) > 0 {
		nl := strings.index_byte(text, '\n')
		line := text if nl < 0 else text[:nl]
		line_start := offset
		line_end := offset + len(line)
		m := margin(transmute([]u8)line)
		vis := line[m:]
		vis_start := line_start + m

		if len(vis) > 0 {
			switch u.kind {
			case .None:
			case .Status:
				_highlight_status_line(&spans, vis, vis_start, line_end, t)
			case .Diff, .Show:
				_highlight_diff_line(&spans, vis, vis_start, line_end, t)
			case .Log:
				if vis[0] == '#' {
					append(&spans, editor.Span{vis_start, line_end, t.comment})
				} else if strings.has_prefix(vis, "*  [staged]") {
					append(&spans, editor.Span{vis_start, line_end, t.string_lit})
				} else if strings.has_prefix(vis, "*  [unstaged]") {
					append(&spans, editor.Span{vis_start, line_end, t.diag_warn})
				} else {
					_highlight_commit_line(&spans, vis, vis_start, t)
				}
			case .Blame:
				if hash, is_commit := _commit_hash(vis); is_commit && !_is_uncommitted(hash) {
					append(&spans, editor.Span{vis_start, vis_start + len(hash), t.number})
				} else if vis[0] == '#' {
					append(&spans, editor.Span{vis_start, line_end, t.comment})
				}
			case .Branches:
				if vis[0] == '#' {
					append(&spans, editor.Span{vis_start, line_end, t.comment})
				} else if vis[0] == '*' {
					append(&spans, editor.Span{vis_start, line_end, t.string_lit})
				}
			}
		}

		if nl < 0 do break
		offset += nl + 1
		text = text[nl + 1:]
	}
	editor.set_spans(d, SPAN_LAYER, d.version, spans[:])
}

@(private)
_highlight_commit_line :: proc(spans: ^[dynamic]editor.Span, vis: string, start: int, t: ^editor.Theme) {
	hash, ok := _commit_hash(vis)
	if !ok do return
	sp := len(hash)
	append(spans, editor.Span{start, start + sp, t.number})
	if sp + 1 < len(vis) && vis[sp + 1] == '(' {
		if close_p := strings.index_byte(vis[sp + 1:], ')'); close_p > 0 {
			append(spans, editor.Span{start + sp + 1, start + sp + 2 + close_p, t.type_name})
		}
	}
}

@(private)
_highlight_status_line :: proc(spans: ^[dynamic]editor.Span, vis: string, start, end: int, t: ^editor.Theme) {
	switch {
	case vis[0] == '#':
		append(spans, editor.Span{start, end, t.comment})
	case vis[0] == '[' && vis[len(vis) - 1] == ']':
		append(spans, editor.Span{start, end, t.keyword})
	case len(vis) >= 3 && vis[1] == ' ' && vis[2] == ' ' && vis[0] != '+' && vis[0] != '-':
		style := t.diag_warn
		switch vis[0] {
		case 'A', 'C': style = t.string_lit
		case 'D', 'U': style = t.diag_error
		case 'R':      style = t.function
		case '?':      style = t.comment
		}
		append(spans, editor.Span{start, start + 1, style})
	case:
		_highlight_diff_line(spans, vis, start, end, t)
	}
}

@(private)
_highlight_diff_line :: proc(spans: ^[dynamic]editor.Span, vis: string, start, end: int, t: ^editor.Theme) {
	switch {
	case strings.has_prefix(vis, "diff ") || strings.has_prefix(vis, "index ") ||
	     strings.has_prefix(vis, "--- ") || strings.has_prefix(vis, "+++ ") ||
	     strings.has_prefix(vis, "commit "):
		append(spans, editor.Span{start, end, t.keyword})
	case strings.has_prefix(vis, "@@ "):
		append(spans, editor.Span{start, end, t.function})
	case vis[0] == '+':
		append(spans, editor.Span{start, end, t.string_lit})
	case vis[0] == '-':
		append(spans, editor.Span{start, end, t.diag_error})
	}
}
