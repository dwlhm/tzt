package git

// Navigable diff, log, show buffers, and editable branches buffer.

import "core:fmt"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "tzt:editor"
import "tzt:rope"

@(private)
LOG_LIMIT :: "200"

@(private)
_raw_diff :: proc(repo: string, scope: Diff_Scope, rel: string) -> (body: string, err: string) {
	args := make([dynamic]string, 0, 8, context.temp_allocator)
	switch scope {
	case .Unstaged:
		append(&args, "diff")
		if rel != "" do append(&args, "--", rel)
	case .Staged:
		append(&args, "diff", "--cached")
		if rel != "" do append(&args, "--", rel)
	case .Untracked:
		append(&args, "diff", "--no-index", "--", "/dev/null", rel)
	}
	res := _run_git(repo, args[:], read_only = true)
	defer _free_result(&res)
	// git diff --no-index exits with 1 when differences are found.
	ok_exit := res.exit_code == 0 || (scope == .Untracked && res.exit_code == 1)
	if !res.ok || !ok_exit do return "", _git_error("diff", res)
	return strings.clone(string(res.stdout), context.temp_allocator), ""
}

@(private)
_load_diff :: proc(state: ^State, scope: Diff_Scope, rel: string, pool: ^rope.Pool) -> (text: ^rope.Node, msg: string, err: string) {
	body, derr := _raw_diff(state.repo, scope, rel)
	if derr != "" do return nil, "", derr
	if len(body) == 0 do body = "# (no diff)\n"
	_index_diff_targets(state, body, rel)
	label := rel if rel != "" else "working tree"
	return rope.from_bytes(pool, transmute([]u8)body), fmt.aprintf("git diff: %s", label), ""
}

@(private)
_load_log :: proc(state: ^State, pool: ^rope.Pool) -> (text: ^rope.Node, msg: string, err: string) {
	label := state.rel if state.rel != "" else filepath.base(state.repo)
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "# history: %s  [Enter: diff/show, -: up]\n", label)

	// Show uncommitted staged/unstaged changes at the top of the timeline.
	staged_n, unstaged_n, untracked_n := 0, 0, 0
	if st_raw, st_err := _git_stdout_scoped(state, "status", {"status", "--porcelain=v1", "-z"}); st_err == "" {
		parts := strings.split(st_raw, "\x00", context.temp_allocator)
		for idx := 0; idx < len(parts); idx += 1 {
			rec := parts[idx]
			if len(rec) < 3 do continue
			x, y := rec[0], rec[1]
			if x == 'R' || x == 'C' do idx += 1 // skip orig path
			if x == '?' && y == '?' {
				unstaged_n += 1
				untracked_n += 1
				continue
			}
			if x != ' ' && x != '?' do staged_n += 1
			if y != ' ' && y != '?' do unstaged_n += 1
		}
	} else {
		delete(st_err)
	}
	state.untracked_only = unstaged_n > 0 && untracked_n == unstaged_n && _is_file_scope(state.repo, state.rel)
	if staged_n > 0 {
		fmt.sbprintf(&b, "*  [staged]    %d %s\n", staged_n, "change" if staged_n == 1 else "changes")
	}
	if unstaged_n > 0 {
		fmt.sbprintf(&b, "*  [unstaged]  %d %s\n", unstaged_n, "change" if unstaged_n == 1 else "changes")
	}

	out, git_err := _git_stdout_scoped(state, "log", {"log", "-n", LOG_LIMIT, "--oneline", "--decorate=short"})
	if git_err != "" {
		delete(git_err)
		strings.write_string(&b, "# (no commits yet)\n")
	} else {
		strings.write_string(&b, out)
	}
	return rope.from_bytes(pool, b.buf[:]), fmt.aprintf("git history: %s", label), ""
}

@(private)
_load_show :: proc(state: ^State, hash: string, pool: ^rope.Pool) -> (text: ^rope.Node, msg: string, err: string) {
	body, git_err := _git_stdout_scoped(state, "show", {"show", "--stat", "--patch", hash})
	if git_err != "" do return nil, "", git_err
	_index_diff_targets(state, body, state.rel)
	return rope.from_bytes(pool, transmute([]u8)body), fmt.aprintf("git show: %s", hash), ""
}

// _index_diff_targets records the target (file, 0-based line) for every line
// of a unified diff so Enter inside any hunk jumps straight to that line.
@(private)
_index_diff_targets :: proc(state: ^State, body: string, default_file: string) {
	for t in state.targets do delete(t.file)
	clear(&state.targets)

	cur_file := default_file
	cur_line := -1
	in_hunk := false
	rest := body

	for len(rest) > 0 {
		nl := strings.index_byte(rest, '\n')
		line := rest if nl < 0 else rest[:nl]
		target := Diff_Target{line = -1}

		switch {
		case strings.has_prefix(line, "diff --git "):
			in_hunk = false
		case strings.has_prefix(line, "+++ b/"):
			cur_file = line[len("+++ b/"):]
			in_hunk = false
		case strings.has_prefix(line, "+++ ") && line != "+++ /dev/null":
			if default_file != "" do cur_file = default_file
			in_hunk = false
		case strings.has_prefix(line, "@@ "):
			if start, ok := _parse_hunk_new_start(line); ok {
				cur_line = start - 1
				in_hunk = true
				if cur_file != "" do target = {max(cur_line, 0), strings.clone(cur_file)}
			}
		case in_hunk && cur_file != "":
			if len(line) > 0 && (line[0] == '+' || line[0] == ' ') {
				target = {max(cur_line, 0), strings.clone(cur_file)}
				cur_line += 1
			} else if len(line) > 0 && line[0] == '-' {
				target = {max(cur_line, 0), strings.clone(cur_file)}
			} else if len(line) > 0 && line[0] == '\\' {
				target = {max(cur_line - 1, 0), strings.clone(cur_file)}
			} else {
				in_hunk = false
			}
		}
		append(&state.targets, target)
		if nl < 0 do break
		rest = rest[nl + 1:]
	}
}

@(private)
_parse_hunk_new_start :: proc(line: string) -> (int, bool) {
	plus := strings.index_byte(line, '+')
	if plus < 0 do return 0, false
	rest := line[plus + 1:]
	end := 0
	for end < len(rest) && rest[end] >= '0' && rest[end] <= '9' do end += 1
	if end == 0 do return 0, false
	n, ok := strconv.parse_int(rest[:end], 10)
	return n, ok && n >= 0
}

@(private)
_follow_diff :: proc(state: ^State, line_number: int) -> editor.Follow_Target {
	if line_number < 0 || line_number >= len(state.targets) do return {}
	t := state.targets[line_number]
	if t.file == "" || t.line < 0 do return {}
	full, err := filepath.join({state.repo, t.file}, context.temp_allocator)
	if err != .None do return {}
	return {path = full, line = t.line}
}

@(private)
_commit_hash :: proc(line: string) -> (hash: string, ok: bool) {
	trimmed := strings.trim_space(line)
	if trimmed == "" || trimmed[0] == '#' do return "", false
	cand, sep, _ := strings.partition(trimmed, " ")
	if sep == "" || len(cand) < 4 do return "", false
	for c in cand {
		is_hex := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
		if !is_hex do return "", false
	}
	return cand, true
}

@(private)
_follow_log :: proc(state: ^State, line: string) -> editor.Follow_Target {
	trimmed := strings.trim_space(line)
	if strings.has_prefix(trimmed, "*  [staged]") {
		return {path = _diff_uri(state.repo, .Staged, state.rel), line = -1}
	}
	if strings.has_prefix(trimmed, "*  [unstaged]") {
		scope := Diff_Scope.Untracked if state.untracked_only else Diff_Scope.Unstaged
		return {path = _diff_uri(state.repo, scope, state.rel), line = -1}
	}
	hash, ok := _commit_hash(trimmed)
	if !ok do return {}
	return {path = _show_uri(state.repo, hash, state.rel), line = -1}
}

// Editable branches buffer (git://branches/<repo>).

@(private)
Branch_Action :: enum {
	Create,
	Create_And_Switch,
	Rename,
	Delete,
	Switch,
}

@(private)
Branch_Step :: struct {
	action: Branch_Action,
	from:   string,
	to:     string,
}

@(private)
_load_branches :: proc(state: ^State, pool: ^rope.Pool) -> (text: ^rope.Node, msg: string, err: string) {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "# branches  (move * to switch, rename, delete, or add line, then :w)\n")
	raw, git_err := _git_stdout(state.repo, "branches", {"for-each-ref", "--format=%(HEAD)\t%(refname:short)", "refs/heads/"})
	if git_err != "" do return nil, "", git_err
	for &e in state.branches do e.present = false
	count := 0
	for line in strings.split_lines_iterator(&raw) {
		head, sep, name := strings.partition(line, "\t")
		if sep == "" || name == "" do continue
		id := _branch_number(state, name, head == "*")
		fmt.sbprintf(&b, "/%d\t%s %s\n", id + 1, "*" if head == "*" else " ", name)
		count += 1
	}
	return rope.from_bytes(pool, b.buf[:]), fmt.aprintf("git branches: %d", count), ""
}

@(private)
_branch_number :: proc(state: ^State, name: string, is_cur: bool) -> int {
	for &entry, i in state.branches {
		if entry.present do continue
		if entry.name == name {
			entry.current = is_cur
			entry.present = true
			return i
		}
	}
	append(&state.branches, Branch_Entry{
		name    = strings.clone(name),
		current = is_cur,
		present = true,
	})
	return len(state.branches) - 1
}

@(private)
_plan_branches :: proc(state: ^State, input: string) -> (steps: [dynamic]Branch_Step, problem: string) {
	context.allocator = context.temp_allocator
	steps = make([dynamic]Branch_Step)
	taken: map[string]bool
	wanted := make([]string, len(state.branches))
	switch_to := ""
	star_count := 0
	text := input

	for line in strings.split_lines_iterator(&text) {
		num, m, has_id := _parse_entry_id(transmute([]u8)line)
		vis := strings.trim_space(line[m:])
		if vis == "" || strings.has_prefix(vis, "#") do continue
		starred := strings.has_prefix(vis, "*")
		if starred {
			star_count += 1
			vis = strings.trim_space(vis[1:])
		}
		if vis == "" || strings.contains_any(vis, " \t") {
			return steps, fmt.tprintf("Invalid branch name: %q", vis)
		}
		if taken[vis] do return steps, fmt.tprintf("Duplicate branch name: %s", vis)
		taken[vis] = true
		if starred do switch_to = vis

		if !has_id {
			append(&steps, Branch_Step{action = .Create_And_Switch if starred else .Create, to = vis})
			if starred do switch_to = ""
			continue
		}
		if num < 1 || num > len(state.branches) do return steps, fmt.tprintf("Unknown branch entry number: %s", vis)
		if wanted[num - 1] != "" do return steps, fmt.tprintf("Duplicate branch entry: %s", vis)
		wanted[num - 1] = vis
	}
	if star_count > 1 do return steps, "More than one branch marked with *"

	cur_name := ""
	for entry, idx in state.branches {
		if !entry.present do continue
		if entry.current do cur_name = entry.name
		if wanted[idx] == "" {
			append(&steps, Branch_Step{action = .Delete, from = entry.name})
		} else if wanted[idx] != entry.name {
			append(&steps, Branch_Step{action = .Rename, from = entry.name, to = wanted[idx]})
			if entry.current do cur_name = wanted[idx]
		}
	}
	if switch_to != "" && switch_to != cur_name {
		append(&steps, Branch_Step{action = .Switch, to = switch_to})
	}
	return steps, ""
}

@(private)
_describe_branches :: proc(steps: []Branch_Step, force: bool) -> string {
	b := strings.builder_make()
	for step in steps {
		if step.action == .Rename {
			fmt.sbprintfln(&b, "rename   %s  ->  %s", step.from, step.to)
		} else if step.action == .Delete {
			fmt.sbprintfln(&b, "delete%s  %s", "!" if force else " ", step.from)
		} else {
			verb := "create  "
			if step.action == .Create_And_Switch do verb = "create* "
			if step.action == .Switch do verb = "switch  "
			fmt.sbprintfln(&b, "%s %s", verb, step.to)
		}
	}
	return strings.to_string(b)
}

@(private)
_execute_branches :: proc(state: ^State, steps: []Branch_Step, force: bool) -> string {
	// Execute Switch and Rename before Delete so deleting the previously active branch works.
	order := [?]Branch_Action{.Rename, .Create, .Create_And_Switch, .Switch, .Delete}
	for kind in order do for step in steps do if step.action == kind {
		res: Git_Result
		switch step.action {
		case .Create:
			res = _run_git(state.repo, {"branch", "--", step.to}, read_only = false)
		case .Create_And_Switch:
			res = _run_git(state.repo, {"checkout", "-b", step.to}, read_only = false)
		case .Rename:
			res = _run_git(state.repo, {"branch", "-m", "--", step.from, step.to}, read_only = false)
		case .Switch:
			res = _run_git(state.repo, {"checkout", step.to}, read_only = false)
		case .Delete:
			flag := "-D" if force else "-d"
			res = _run_git(state.repo, {"branch", flag, "--", step.from}, read_only = false)
		}
		defer _free_result(&res)
		if !res.ok || res.exit_code != 0 do return _git_error("branch", res)
	}
	return ""
}
