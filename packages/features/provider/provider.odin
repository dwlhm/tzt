package provider

// Generic CLI Source Provider: maps any URI scheme "<scheme>://..." configured
// via "source <scheme> <cmdline>" to an external executable speaking a plain
// text load/plan/save protocol.
//
// Protocol:
//   <cmd> load <uri>                 stdout: buffer text (optional @tzt header)
//   <cmd> plan <uri>                 stdin: edited text; stdout: consent plan
//   <cmd> save <uri> [--force]       stdin: edited text; stdout: refreshed text
//
// Optional @tzt header at the start of load/save stdout:
//   @tzt
//   parent <uri-or-path>
//   message <status-line>
//   readonly
//   follow <0-based-line> <target-path-or-uri> [<0-based-target-line> [<0-based-byte-in-it>]]
//   ---
//   <buffer text...>

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:unicode/utf8"
import "tzt:disk"
import "tzt:editor"
import "tzt:jobs"
import "tzt:rope"

Provider :: struct {
	schemes: [dynamic]string,
}

@(private)
Target :: struct {
	path:   string,
	line:   int,
	column: Maybe(int),
}

@(private)
State :: struct {
	scheme:   string,
	cmdline:  string,
	cwd:      string,
	parent:   string,
	readonly: bool,
	follows:  map[int]Target,
}

@(private)
reg_mu: sync.Mutex
@(private)
reg_map: map[string]string

add :: proc(e: ^editor.Editor) -> ^Provider {
	p := new(Provider)
	append(&e.sources, editor.Source{
		load        = load,
		save        = save,
		forget      = forget,
		margin      = margin,
		follow      = follow,
		parent      = parent,
		dismissable = true,
	})
	editor.add_command(e, "source-config", {run = _cmd_config, data = p, description = "let a program serve a scheme: source-config <scheme> <command>"})
	editor.add_command(e, "open", {run = _cmd_open, description = "open a path or address; {file}, {dir} and {line} are filled in"})
	return p
}

remove :: proc(p: ^Provider) {
	if p == nil do return
	sync.mutex_lock(&reg_mu)
	for s in p.schemes {
		if s in reg_map {
			key, val := delete_key(&reg_map, s)
			delete(key)
			delete(val)
		}
		delete(s)
	}
	if len(reg_map) == 0 {
		delete(reg_map)
		reg_map = {}
	}
	sync.mutex_unlock(&reg_mu)
	delete(p.schemes)
	free(p)
}

@(private)
_register :: proc(p: ^Provider, scheme, cmdline: string) {
	sync.mutex_lock(&reg_mu)
	defer sync.mutex_unlock(&reg_mu)
	if scheme in reg_map {
		old_key, old_val := delete_key(&reg_map, scheme)
		delete(old_key)
		delete(old_val)
	} else {
		append(&p.schemes, strings.clone(scheme))
	}
	reg_map[strings.clone(scheme)] = strings.clone(cmdline)
}

@(private)
_lookup :: proc(scheme: string, allocator := context.temp_allocator) -> (string, bool) {
	sync.mutex_lock(&reg_mu)
	defer sync.mutex_unlock(&reg_mu)
	if cmd, ok := reg_map[scheme]; ok {
		return strings.clone(cmd, allocator), true
	}
	return "", false
}

@(private)
_cmd_config :: proc(e: ^editor.Editor, data: rawptr, arguments: string, _: bool) {
	p := (^Provider)(data)
	trimmed := strings.trim_space(arguments)
	scheme, sep, rest := strings.partition(trimmed, " ")
	cmdline := strings.trim_space(rest)
	if sep == "" || scheme == "" || cmdline == "" || !_valid_scheme(scheme) {
		editor.fail(e, "Usage: source <scheme> <command>")
		return
	}
	_register(p, scheme, cmdline)
}

@(private)
_valid_scheme :: proc(s: string) -> bool {
	if len(s) == 0 do return false
	for c in s {
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_'
		if !ok do return false
	}
	return true
}

// :open expands {file}, {dir}, and {line} (1-based) and opens the resulting URI/path.
@(private)
Open_Expand_Job :: struct {
	e:         ^editor.Editor,
	tmpl:      string,
	file_val:  string,
	line_val:  string,
	expanded:  string,
	ticket:    u64,
	cancelled: bool,
}

@(private)
_expand_open_work :: proc(data: rawptr) {
	job := (^Open_Expand_Job)(data)
	if sync.atomic_load(&job.cancelled) do return
	dir_val := ""
	if job.file_val != "" && !strings.contains(job.file_val, "://") {
		info: posix.stat_t
		if posix.stat(disk.c_path(job.file_val), &info) == .OK && posix.S_ISDIR(info.st_mode) {
			dir_val = job.file_val
		} else {
			dir_val = filepath.dir(job.file_val)
		}
	} else if cwd, err := os.get_working_directory(context.temp_allocator); err == nil {
		dir_val = cwd
	}
	expanded, _ := strings.replace_all(job.tmpl, "{file}", job.file_val, context.temp_allocator)
	expanded, _ = strings.replace_all(expanded, "{dir}", dir_val, context.temp_allocator)
	expanded, _ = strings.replace_all(expanded, "{line}", job.line_val, context.temp_allocator)
	job.expanded = strings.clone(expanded)
}

@(private)
_expand_open_done :: proc(data: rawptr) {
	job := (^Open_Expand_Job)(data)
	e := job.e
	defer {
		delete(job.tmpl)
		delete(job.file_val)
		delete(job.line_val)
		delete(job.expanded)
		free(job)
	}
	if !editor.unhold(e, job.ticket) || sync.atomic_load(&job.cancelled) do return
	editor.open(e, job.expanded)
}

@(private)
_cmd_open :: proc(e: ^editor.Editor, _: rawptr, arguments: string, _: bool) {
	tmpl := strings.trim_space(arguments)
	if tmpl == "" {
		editor.fail(e, "Usage: :open <path-or-uri>")
		return
	}
	file_val := e.current.path
	line_val := fmt.tprintf("%d", rope.line_of(e.current.text, e.current.view.cursor) + 1)
	if !strings.contains(tmpl, "{dir}") {
		expanded, _ := strings.replace_all(tmpl, "{file}", file_val, context.temp_allocator)
		expanded, _ = strings.replace_all(expanded, "{line}", line_val, context.temp_allocator)
		editor.open(e, expanded)
		return
	}
	job := new(Open_Expand_Job)
	job.e = e
	job.tmpl = strings.clone(tmpl)
	job.file_val = strings.clone(file_val)
	job.line_val = strings.clone(line_val)
	job.ticket = editor.hold(e, &job.cancelled)
	jobs.start(&e.jobs, job, _expand_open_work, _expand_open_done)
}

@(private)
_scheme_of :: proc(uri: string) -> (string, bool) {
	idx := strings.index(uri, "://")
	if idx <= 0 do return "", false
	return uri[:idx], true
}

@(private)
margin :: proc(line: []u8) -> int {
	if len(line) < 3 || line[0] != '/' do return 0
	for i := 1; i < len(line); i += 1 {
		b := line[i]
		if b == '\t' do return i + 1 if i > 1 else 0
		if b < '0' || b > '9' do return 0
	}
	return 0
}

@(private)
forget :: proc(raw: rawptr) {
	if raw == nil do return
	s := (^State)(raw)
	delete(s.scheme)
	delete(s.cmdline)
	delete(s.cwd)
	delete(s.parent)
	_clear_follows(&s.follows)
	delete(s.follows)
	free(s)
}

@(private)
_clear_follows :: proc(m: ^map[int]Target) {
	for _, v in m do delete(v.path)
	clear(m)
}

@(private)
load :: proc(path: string, out: ^editor.Loaded) -> editor.Load_Status {
	scheme, is_uri := _scheme_of(path)
	if !is_uri do return .Not_Mine
	cmdline, found := _lookup(scheme)
	if !found do return .Not_Mine

	cwd, cwd_err := os.get_working_directory(context.temp_allocator)
	if cwd_err != nil do cwd = ""
	res := _exec_provider(cmdline, {"load", path}, cwd, "")
	defer disk.free_process_result(&res)
	if !res.ok || res.exit_code != 0 {
		out.message = _cli_error(scheme, "load", res)
		return .Failed
	}

	state := new(State)
	state.scheme = strings.clone(scheme)
	state.cmdline = strings.clone(cmdline)
	state.cwd = strings.clone(cwd)
	body, msg := _apply_response(state, string(res.stdout))
	out.state = state
	out.text, out.draft = rope.from_bytes(&out.pool, transmute([]u8)body), _draft_of(state)
	out.message = msg if msg != "" else fmt.aprintf("%s: loaded", scheme)
	return .Loaded
}

@(private)
_draft_of :: proc(state: ^State) -> int {
	return editor.READOUT if state.readonly else 0
}

@(private)
save :: proc(s: ^editor.Save) -> editor.Save_Status {
	state := (^State)(s.state)
	if state == nil {
		s.message = strings.clone("This was not loaded from its source")
		return .Failed
	}
	raw := make([]u8, rope.length(s.text), context.temp_allocator)
	edited := string(rope.read(s.text, 0, raw))

	plan_res := _exec_provider(state.cmdline, {"plan", s.path}, state.cwd, edited)
	defer disk.free_process_result(&plan_res)
	if !plan_res.ok || plan_res.exit_code != 0 {
		s.message = _cli_error(state.scheme, "plan", plan_res)
		return .Failed
	}
	plan_str := string(plan_res.stdout)
	if strings.trim_space(plan_str) == "" {
		s.message = fmt.aprintf("%s: no changes", state.scheme)
		return .Saved
	}
	if plan_str != s.agreed {
		s.plan = strings.clone(plan_str)
		return .Needs_Consent
	}

	save_args := []string{"save", s.path, "--force"} if s.force else []string{"save", s.path}
	save_res := _exec_provider(state.cmdline, save_args, state.cwd, edited)
	defer disk.free_process_result(&save_res)
	if !save_res.ok || save_res.exit_code != 0 {
		s.message = _cli_error(state.scheme, "save", save_res)
		return .Failed
	}
	if len(save_res.stdout) > 0 {
		next := new(State)
		next.scheme = strings.clone(state.scheme)
		next.cmdline = strings.clone(state.cmdline)
		next.cwd = strings.clone(state.cwd)
		body, msg := _apply_response(next, string(save_res.stdout))
		s.state = next
		s.fresh, s.draft = rope.from_bytes(&s.pool, transmute([]u8)body), _draft_of(next)
		s.renewed = true
		s.message = msg if msg != "" else fmt.aprintf("%s: saved", state.scheme)
	} else {
		s.message = fmt.aprintf("%s: saved", state.scheme)
	}
	return .Saved
}

@(private)
follow :: proc(raw: rawptr, _: string, line: string, line_number: int) -> editor.Follow_Target {
	state := (^State)(raw)
	if state == nil do return {}
	if t, ok := state.follows[line_number]; ok {
		return {path = t.path, line = t.line, column = t.column}
	}
	// Fallback: recognize "path:line" or "path:line:column" (1-based) on the visible line.
	vis := strings.trim_space(line[margin(transmute([]u8)line):])
	if colon := strings.index_byte(vis, ':'); colon > 0 {
		cand := vis[:colon]
		rest := vis[colon + 1:]
		if n, after, ok := _leading_number(rest); ok {
			if strings.contains_any(cand, " \t") do return {}
			full := cand if filepath.is_abs(cand) || strings.contains(cand, "://") else fmt.tprintf("%s/%s", strings.trim_suffix(state.cwd, "/"), cand)
			return {path = full, line = n - 1, column = _column_in(after)}
		}
	}
	return {}
}

// _leading_number reads the number from 1 that s starts with.
@(private)
_leading_number :: proc(s: string) -> (n: int, rest: string, ok: bool) {
	digits := 0
	for digits < len(s) && s[digits] >= '0' && s[digits] <= '9' do digits += 1
	n, ok = strconv.parse_int(s[:digits], 10)
	return n, s[digits:], ok && n >= 1
}

// _column_in reads the ":column" that s starts with. A number that goes on as
// something else, like "7a" or "1.5", is the text of the line.
@(private)
_column_in :: proc(s: string) -> Maybe(int) {
	if !strings.has_prefix(s, ":") do return nil
	n, rest, ok := _leading_number(s[1:])
	if !ok do return nil
	if rest != "" do switch rest[0] {
	case 'a' ..= 'z', 'A' ..= 'Z', '_', '.', utf8.RUNE_SELF ..= 0xff: return nil
	}
	return n - 1
}

@(private)
parent :: proc(raw: rawptr, _: string) -> string {
	state := (^State)(raw)
	if state == nil do return ""
	return state.parent
}

// _apply_response parses an optional "@tzt\n...\n---\n" header block and returns
// the remaining buffer body plus an optional allocated status message.
@(private)
_apply_response :: proc(state: ^State, raw: string) -> (body: string, msg: string) {
	delete(state.parent)
	state.parent = ""
	state.readonly = false
	_clear_follows(&state.follows)

	if !strings.has_prefix(raw, "@tzt\n") do return raw, ""
	rest := raw[len("@tzt\n"):]
	for len(rest) > 0 {
		nl := strings.index_byte(rest, '\n')
		line := rest if nl < 0 else rest[:nl]
		rest = "" if nl < 0 else rest[nl + 1:]
		if line == "---" do return rest, msg
		key, _, val := strings.partition(line, " ")
		switch key {
		case "parent":
			delete(state.parent)
			state.parent = strings.clone(strings.trim_space(val))
		case "message":
			delete(msg)
			msg = strings.clone(strings.trim_space(val))
		case "readonly":
			state.readonly = true
		case "follow":
			_parse_follow_directive(state, strings.trim_space(val))
		}
	}
	return "", msg
}

@(private)
_parse_follow_directive :: proc(state: ^State, val: string) {
	line_s, sep1, rest1 := strings.partition(val, " ")
	if sep1 == "" do return
	line_num, ok_line := strconv.parse_int(line_s, 10)
	if !ok_line || line_num < 0 do return
	target_path, _, place := strings.partition(strings.trim_left_space(rest1), " ")
	if target_path == "" do return
	target := Target{line = -1}
	line_text, _, column_text := strings.partition(strings.trim_space(place), " ")
	if parsed, ok_t := strconv.parse_int(line_text, 10); ok_t {
		target.line = parsed
		if column, ok_c := strconv.parse_int(strings.trim_space(column_text), 10); ok_c && column >= 0 do target.column = column
	}
	if old, existed := state.follows[line_num]; existed do delete(old.path)
	target.path = strings.clone(target_path)
	state.follows[line_num] = target
}

@(private)
_exec_provider :: proc(cmdline: string, extra: []string, cwd, stdin_data: string) -> disk.Process_Result {
	parts := strings.fields(cmdline, context.temp_allocator)
	if len(parts) == 0 do return {}
	argv := make([dynamic]string, 0, len(parts) + len(extra), context.temp_allocator)
	for p in parts do append(&argv, p)
	for e in extra do append(&argv, e)
	return disk.run_command(argv[:], cwd, stdin_data)
}

@(private)
_cli_error :: proc(scheme, op: string, r: disk.Process_Result) -> string {
	msg := strings.trim_space(string(r.stderr))
	if msg == "" do msg = strings.trim_space(string(r.stdout))
	if msg == "" do return fmt.aprintf("%s %s failed (exit %d)", scheme, op, r.exit_code)
	if nl := strings.index_byte(msg, '\n'); nl >= 0 do msg = msg[:nl]
	return fmt.aprintf("%s %s: %s", scheme, op, msg)
}
