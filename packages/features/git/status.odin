package git

// Editable git status buffer (git://status/<repo>).
// Moving lines between [staged] and [unstaged] stages/unstages; deleting a line
// discards (tracked) or trashes (untracked); writing text under [commit] commits.

import "core:fmt"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "tzt:disk"
import "tzt:editor"
import "tzt:rope"

@(private)
Section :: enum {
	None,
	Commit,
	Staged,
	Unstaged,
	Diff,
}

@(private)
Status_Action :: enum {
	Stage,
	Unstage,
	Discard_Worktree,
	Trash_Untracked,
	Commit,
}

@(private)
Status_Step :: struct {
	action: Status_Action,
	path:   string, // file path, or commit message for .Commit
}

@(private)
_load_status :: proc(state: ^State, pool: ^rope.Pool) -> (text: ^rope.Node, msg: string, err: string) {
	raw, git_err := _git_stdout_scoped(state, "status", {"status", "--porcelain=v2", "--branch", "-z"})
	if git_err != "" do return nil, "", git_err

	branch := "(detached)"
	ahead, behind := 0, 0
	state.unborn = false
	for &e in state.status do e.present = false

	staged_ids := make([dynamic]int, context.temp_allocator)
	unstaged_ids := make([dynamic]int, context.temp_allocator)

	i := 0
	for i < len(raw) {
		end := strings.index_byte(raw[i:], 0)
		rec := raw[i:] if end < 0 else raw[i:i + end]
		i = len(raw) if end < 0 else i + end + 1
		if len(rec) == 0 do continue

		switch rec[0] {
		case '#':
			if strings.has_prefix(rec, "# branch.head ") {
				branch = rec[len("# branch.head "):]
			} else if strings.has_prefix(rec, "# branch.oid (initial)") {
				state.unborn = true
			} else if strings.has_prefix(rec, "# branch.ab ") {
				ab := rec[len("# branch.ab "):]
				a_s, _, b_s := strings.partition(ab, " ")
				if len(a_s) > 1 do ahead, _ = strconv.parse_int(a_s[1:], 10)
				if len(b_s) > 1 do behind, _ = strconv.parse_int(b_s[1:], 10)
			}
		case '1', '2':
			if len(rec) < 4 do continue
			x, y := rec[2], rec[3]
			path := _nth_space_tail(rec, 8 if rec[0] == '1' else 9)
			if rec[0] == '2' {
				// Renamed/copied records carry an extra NUL-terminated origPath token.
				if i < len(raw) {
					orig_end := strings.index_byte(raw[i:], 0)
					i = len(raw) if orig_end < 0 else i + orig_end + 1
				}
			}
			if path == "" do continue
			if x != '.' do append(&staged_ids, _status_number(state, path, .Staged, x))
			if y != '.' do append(&unstaged_ids, _status_number(state, path, .Unstaged, y))
		case 'u':
			if len(rec) < 4 do continue
			path := _nth_space_tail(rec, 10)
			if path != "" do append(&unstaged_ids, _status_number(state, path, .Unstaged, 'U'))
		case '?':
			if len(rec) < 3 do continue
			path := rec[2:]
			append(&unstaged_ids, _status_number(state, path, .Unstaged, '?'))
		}
	}

	b := strings.builder_make(context.temp_allocator)
	scope_label := state.rel if state.rel != "" else filepath.base(state.repo)
	if ahead > 0 || behind > 0 {
		fmt.sbprintf(&b, "# scope: %s  (branch: %s, +%d/-%d)  [Enter: branches]\n", scope_label, branch, ahead, behind)
	} else {
		fmt.sbprintf(&b, "# scope: %s  (branch: %s)  [Enter: branches]\n", scope_label, branch)
	}
	strings.write_string(&b, "\n[commit]\n\n[staged]\n")
	for id in staged_ids {
		entry := state.status[id]
		fmt.sbprintf(&b, "/%d\t%c  %s\n", id + 1, entry.code, entry.path)
	}
	strings.write_string(&b, "\n[unstaged]\n")
	has_untracked := false
	for id in unstaged_ids {
		entry := state.status[id]
		if entry.code == '?' do has_untracked = true
		fmt.sbprintf(&b, "/%d\t%c  %s\n", id + 1, entry.code, entry.path)
	}

	// For a single-file scope, embed its diff directly so gs shows changes immediately
	// while still allowing stage/unstage/commit via :w and Enter hunk jump.
	if _is_file_scope(state.repo, state.rel) {
		strings.write_string(&b, "\n[diff]\n")
		wrote_diff := false
		if len(unstaged_ids) > 0 {
			scope := Diff_Scope.Untracked if has_untracked else Diff_Scope.Unstaged
			if d, derr := _raw_diff(state.repo, scope, state.rel); derr == "" && len(d) > 0 {
				strings.write_string(&b, d)
				wrote_diff = true
			} else if derr != "" {
				delete(derr)
			}
		}
		if len(staged_ids) > 0 {
			if d, derr := _raw_diff(state.repo, .Staged, state.rel); derr == "" && len(d) > 0 {
				if wrote_diff do strings.write_string(&b, "\n# staged diff\n")
				strings.write_string(&b, d)
				wrote_diff = true
			} else if derr != "" {
				delete(derr)
			}
		}
		if !wrote_diff {
			strings.write_string(&b, "# (clean)\n")
		}
		_index_diff_targets(state, strings.to_string(b), state.rel)
	}

	return rope.from_bytes(pool, b.buf[:]), fmt.aprintf("git: %s (%s: %d staged, %d unstaged)", scope_label, branch, len(staged_ids), len(unstaged_ids)), ""
}

@(private)
_is_file_scope :: proc(repo, rel: string) -> bool {
	if rel == "" do return false
	full := fmt.tprintf("%s/%s", strings.trim_suffix(repo, "/"), rel)
	if info, ok := disk.look(full); ok {
		return !posix.S_ISDIR(info.st_mode)
	}
	return true // deleted tracked file
}

// _nth_space_tail returns the remainder of s after n single-space separators.
@(private)
_nth_space_tail :: proc(s: string, spaces: int) -> string {
	seen := 0
	for i := 0; i < len(s); i += 1 {
		if s[i] == ' ' {
			seen += 1
			if seen == spaces do return s[i + 1:]
		}
	}
	return ""
}

@(private)
_status_number :: proc(state: ^State, path: string, section: Section, code: u8) -> int {
	for &entry, i in state.status {
		if entry.present do continue
		if entry.path == path && entry.section == section {
			entry.code = code
			entry.present = true
			return i
		}
	}
	append(&state.status, Status_Entry{
		path    = strings.clone(path),
		section = section,
		code    = code,
		present = true,
	})
	return len(state.status) - 1
}

@(private)
_follow_status :: proc(state: ^State, line: string, line_number: int) -> editor.Follow_Target {
	num, m, has_id := _parse_entry_id(transmute([]u8)line)
	vis := strings.trim_space(line[m:])
	if vis == "" do return {}
	if strings.has_prefix(vis, "# scope:") || strings.has_prefix(vis, "# branch:") {
		return {path = _branches_uri(state.repo), line = -1}
	}
	if has_id && num >= 1 && num <= len(state.status) {
		entry := state.status[num - 1]
		scope := Diff_Scope.Staged if entry.section == .Staged else Diff_Scope.Unstaged
		if entry.code == '?' do scope = .Untracked
		return {path = _diff_uri(state.repo, scope, entry.path), line = -1}
	}
	return _follow_diff(state, line_number)
}

@(private)
_plan_status :: proc(state: ^State, input: string) -> (steps: [dynamic]Status_Step, problem: string) {
	context.allocator = context.temp_allocator
	text := input

	in_staged := make([]bool, len(state.status))
	in_unstaged := make([]bool, len(state.status))
	commit_lines := make([dynamic]string)
	section := Section.None

	for line in strings.split_lines_iterator(&text) {
		num, m, has_id := _parse_entry_id(transmute([]u8)line)
		vis := line[m:]
		trimmed := strings.trim_space(vis)
		if !has_id {
			switch trimmed {
			case "[commit]":
				section = .Commit
				continue
			case "[staged]":
				section = .Staged
				continue
			case "[unstaged]":
				section = .Unstaged
				continue
			case "[diff]":
				section = .Diff
				continue
			}
			if section == .Diff || strings.has_prefix(trimmed, "#") do continue
			if section == .Commit {
				append(&commit_lines, vis)
				continue
			}
			if trimmed == "" do continue
			return steps, fmt.tprintf("Unexpected line in git status: %s", trimmed)
		}
		if num < 1 || num > len(state.status) {
			return steps, fmt.tprintf("Unknown git entry number: %s", trimmed)
		}
		idx := num - 1
		#partial switch section {
		case .Staged:
			if in_staged[idx] do return steps, fmt.tprintf("Duplicate entry in [staged]: %s", state.status[idx].path)
			in_staged[idx] = true
		case .Unstaged:
			if in_unstaged[idx] do return steps, fmt.tprintf("Duplicate entry in [unstaged]: %s", state.status[idx].path)
			in_unstaged[idx] = true
		case:
			return steps, fmt.tprintf("Entry outside [staged]/[unstaged]: %s", state.status[idx].path)
		}
	}

	steps = make([dynamic]Status_Step)
	staged_after := 0
	for entry, idx in state.status {
		if !entry.present do continue
		switch entry.section {
		case .None, .Commit, .Diff:
		case .Staged:
			if in_staged[idx] {
				staged_after += 1
			} else {
				append(&steps, Status_Step{.Unstage, entry.path})
			}
		case .Unstaged:
			if in_staged[idx] {
				append(&steps, Status_Step{.Stage, entry.path})
				staged_after += 1
			} else if !in_unstaged[idx] {
				action := Status_Action.Trash_Untracked if entry.code == '?' else Status_Action.Discard_Worktree
				append(&steps, Status_Step{action, entry.path})
			}
		}
	}

	commit_msg := _clean_commit_message(commit_lines[:])
	if commit_msg != "" {
		if staged_after == 0 {
			return steps, "Nothing staged to commit"
		}
		append(&steps, Status_Step{.Commit, commit_msg})
	}
	return steps, ""
}

@(private)
_clean_commit_message :: proc(lines: []string) -> string {
	first, last := 0, len(lines) - 1
	for first <= last && strings.trim_space(lines[first]) == "" do first += 1
	for last >= first && strings.trim_space(lines[last]) == "" do last -= 1
	if first > last do return ""
	return strings.join(lines[first:last + 1], "\n", context.temp_allocator)
}

@(private)
_describe_status :: proc(steps: []Status_Step) -> string {
	b := strings.builder_make()
	for step in steps do switch step.action {
	case .Stage:
		fmt.sbprintfln(&b, "stage    %s", step.path)
	case .Unstage:
		fmt.sbprintfln(&b, "unstage  %s", step.path)
	case .Discard_Worktree:
		fmt.sbprintfln(&b, "discard  %s", step.path)
	case .Trash_Untracked:
		fmt.sbprintfln(&b, "trash    %s", step.path)
	case .Commit:
		first, _, _ := strings.partition(step.path, "\n")
		fmt.sbprintfln(&b, "commit   %s", first)
	}
	return strings.to_string(b)
}

@(private)
_execute_status :: proc(state: ^State, steps: []Status_Step) -> string {
	trash_dir := ""
	trash_idx := 0
	for step in steps {
		switch step.action {
		case .Stage:
			res := _run_git(state.repo, {"add", "--", step.path}, read_only = false)
			defer _free_result(&res)
			if !res.ok || res.exit_code != 0 do return _git_error("add", res)
		case .Unstage:
			args := []string{"rm", "--cached", "--", step.path} if state.unborn else []string{"reset", "HEAD", "--", step.path}
			res := _run_git(state.repo, args, read_only = false)
			defer _free_result(&res)
			if !res.ok || res.exit_code != 0 do return _git_error("unstage", res)
		case .Discard_Worktree:
			res := _run_git(state.repo, {"checkout", "--", step.path}, read_only = false)
			defer _free_result(&res)
			if !res.ok || res.exit_code != 0 do return _git_error("discard", res)
		case .Trash_Untracked:
			if trash_dir == "" {
				err: string
				trash_dir, err = disk.trash_directory()
				if err != "" do return err
			}
			src := fmt.tprintf("%s/%s", strings.trim_suffix(state.repo, "/"), step.path)
			dst := fmt.tprintf("%s/%d-%s", trash_dir, trash_idx, filepath.base(step.path))
			trash_idx += 1
			if !disk.rename_exclusive(src, dst) do return disk.problem(step.path)
		case .Commit:
			res := _run_git(state.repo, {"commit", "-F", "-"}, read_only = false, stdin_data = step.path)
			defer _free_result(&res)
			if !res.ok || res.exit_code != 0 do return _git_error("commit", res)
		}
	}
	return ""
}
