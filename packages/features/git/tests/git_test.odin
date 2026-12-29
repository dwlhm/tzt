package git_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:rope"
import "tzt:testkit"

git_exec :: proc(t: ^testing.T, repo: string, args: []string) -> string {
	argv := make([dynamic]string, 0, len(args) + 1, context.temp_allocator)
	append(&argv, "git")
	for a in args do append(&argv, a)

	out_r, out_w, err1 := os.pipe()
	testing.expect(t, err1 == nil, "pipe stdout")
	proc_h, err2 := os.process_start({
		working_dir = repo,
		command     = argv[:],
		stdout      = out_w,
		stderr      = out_w,
	})
	os.close(out_w)
	testing.expect(t, err2 == nil, "start git")

	buf := make([dynamic]u8, context.temp_allocator)
	chunk: [2048]u8 = ---
	for {
		n, rerr := os.read(out_r, chunk[:])
		if n > 0 do append(&buf, ..chunk[:n])
		if rerr != nil || n == 0 do break
	}
	os.close(out_r)
	state, werr := os.process_wait(proc_h)
	testing.expect(t, werr == nil, "wait git")
	testing.expectf(t, state.exit_code == 0, "git %v failed (%d): %s", args, state.exit_code, string(buf[:]))
	return strings.trim_space(string(buf[:]))
}

init_repo :: proc(t: ^testing.T, name: string) -> string {
	dir := testkit.scratch(t, name)
	git_exec(t, dir, {"init", "-b", "main"})
	git_exec(t, dir, {"config", "user.name", "Test User"})
	git_exec(t, dir, {"config", "user.email", "test@example.com"})
	testkit.write(t, dir, "hello.txt", "line 1\nline 2\nline 3\nline 4\n")
	git_exec(t, dir, {"add", "hello.txt"})
	git_exec(t, dir, {"commit", "-m", "initial commit"})
	return dir
}

replace_doc :: proc(k: ^testkit.Kit, content: string) {
	d := k.e.current
	editor.insert(&k.e, 0, rope.length(d.text), content)
}

@(private = "file")
consent_text :: proc(k: ^testkit.Kit) -> string {
	p := k.e.consent.plan
	if p == nil do return ""
	return string(rope.read(p, 0, make([]u8, rope.length(p), context.temp_allocator)))
}

@(private = "file")
find_line :: proc(text, needle: string) -> int {
	rest := text
	idx := 0
	for line in strings.split_lines_iterator(&rest) {
		if strings.contains(line, needle) do return idx
		idx += 1
	}
	return -1
}

@(test)
status_stage_unstage_commit_and_parent :: proc(t: ^testing.T) {
	repo := init_repo(t, "git-status")
	defer testkit.discard(repo)

	testkit.write(t, repo, "hello.txt", "line 1\nline 2 edited\nline 3\nline 4\n")
	testkit.write(t, repo, "extra.txt", "untracked\n")

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.open(&k, fmt.tprintf("%s/hello.txt", repo))
	testkit.press(&k, "gs")
	// gs on an active file scopes to that file and embeds its diff directly.
	testing.expect_value(t, k.e.current.path, fmt.tprintf("git://status%s?hello.txt", repo))

	txt := testkit.text(&k)
	testing.expect(t, strings.contains(txt, "# scope: hello.txt  (branch: main)"), "shows scoped branch header")
	testing.expect(t, strings.contains(txt, "M  hello.txt"), "shows active file change")
	testing.expect(t, !strings.contains(txt, "extra.txt"), "excludes unrelated untracked file")
	testing.expect(t, strings.contains(txt, "[diff]"), "embeds file diff directly in gs")
	testing.expect(t, strings.contains(txt, "+line 2 edited"), "shows diff lines inline")

	// Enter on an inline diff hunk line inside gs jumps straight to hello.txt line 2 (0-based 1).
	diff_row := find_line(txt, "+line 2 edited")
	testing.expect(t, diff_row >= 0, "inline diff line found")
	editor.move(k.e.current, rope.line_start(k.e.current.text, diff_row))
	testkit.press(&k, "\r")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("%s/hello.txt", repo))
	testing.expect_value(t, rope.line_of(k.e.current.text, k.e.current.view.cursor), 1)

	// Re-open gs, move hello.txt from [unstaged] to [staged] and commit directly.
	testkit.press(&k, "gs")
	txt = testkit.text(&k)
	hello_line := ""
	rest := txt
	for line in strings.split_lines_iterator(&rest) {
		if strings.contains(line, "hello.txt") && strings.has_prefix(line, "/") {
			hello_line = strings.clone(line, context.temp_allocator)
		}
	}
	edited := fmt.tprintf(
		"# scope: hello.txt  (branch: main)  [Enter: branches]\n\n[commit]\nupdate hello\n\n[staged]\n%s\n\n[unstaged]\n\n[diff]\n+ignored\n",
		hello_line,
	)
	replace_doc(&k, edited)
	testkit.press(&k, ":w\r")
	testing.expect(t, k.e.consent.active, "consent prompt shown before stage+commit")
	plan := consent_text(&k)
	testing.expect(t, strings.contains(plan, "stage    hello.txt"))
	testing.expect(t, strings.contains(plan, "commit   update hello"))
	testkit.press(&k, "y")

	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, git_exec(t, repo, {"log", "-1", "--format=%s"}), "update hello")
	testing.expect(t, strings.contains(testkit.text(&k), "# (clean)"), "file diff is now clean")

	// Pressing '-' walks up from file scope -> repo status -> repo directory.
	testkit.press(&k, "-")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("git://status%s", repo))
	testing.expect(t, strings.contains(testkit.text(&k), "extra.txt"), "repo-level status shows extra.txt")
	testkit.press(&k, "-")
	testing.expect_value(t, k.e.current.path, repo)
}

@(test)
gs_and_gh_scope_to_file_and_directory :: proc(t: ^testing.T) {
	repo := init_repo(t, "git-scoped")
	defer testkit.discard(repo)

	testing.expect(t, os.make_directory_all(fmt.tprintf("%s/sub", repo)) == nil)
	testing.expect(t, os.make_directory_all(fmt.tprintf("%s/other", repo)) == nil)
	testkit.write(t, repo, "sub/a.txt", "a1\n")
	testkit.write(t, repo, "sub/b.txt", "b1\n")
	testkit.write(t, repo, "other/c.txt", "c1\n")
	git_exec(t, repo, {"add", "sub/a.txt", "sub/b.txt"})
	git_exec(t, repo, {"commit", "-m", "add sub files"})
	git_exec(t, repo, {"add", "other/c.txt"})
	git_exec(t, repo, {"commit", "-m", "add other file"})

	// Stage sub/a.txt, leave sub/b.txt and other/c.txt unstaged.
	testkit.write(t, repo, "sub/a.txt", "a2\n")
	git_exec(t, repo, {"add", "sub/a.txt"})
	testkit.write(t, repo, "sub/b.txt", "b2\n")
	testkit.write(t, repo, "other/c.txt", "c2\n")

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	// 1. gs from active file sub/a.txt: scoped status + inline staged diff.
	testkit.open(&k, fmt.tprintf("%s/sub/a.txt", repo))
	testkit.press(&k, "gs")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("git://status%s?sub/a.txt", repo))
	file_txt := testkit.text(&k)
	testing.expect(t, strings.contains(file_txt, "M  sub/a.txt"))
	testing.expect(t, strings.contains(file_txt, "+a2"))
	testing.expect(t, !strings.contains(file_txt, "sub/b.txt"))
	testing.expect(t, !strings.contains(file_txt, "other/c.txt"))

	// 2. gh from active file sub/a.txt: shows * [staged] + scoped commits, and '-' walks up scope.
	testkit.open(&k, fmt.tprintf("%s/sub/a.txt", repo))
	testkit.press(&k, "gh")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("git://log%s?sub/a.txt", repo))
	hist_txt := testkit.text(&k)
	testing.expect(t, strings.contains(hist_txt, "*  [staged]    1 change"), "shows staged entry in gh")
	testing.expect(t, !strings.contains(hist_txt, "*  [unstaged]"), "no unstaged entry for sub/a.txt")
	testing.expect(t, strings.contains(hist_txt, "add sub files"))
	testing.expect(t, !strings.contains(hist_txt, "add other file"))

	// Enter on * [staged] opens staged diff for sub/a.txt.
	staged_row := find_line(hist_txt, "*  [staged]")
	editor.move(k.e.current, rope.line_start(k.e.current.text, staged_row))
	testkit.press(&k, "\r")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("git://diff/staged%s?sub/a.txt", repo))

	// Enter on commit in gh opens scoped git://show.
	testkit.open(&k, fmt.tprintf("git://log%s?sub/a.txt", repo))
	commit_row := find_line(testkit.text(&k), "add sub files")
	editor.move(k.e.current, rope.line_start(k.e.current.text, commit_row))
	testkit.press(&k, "\r")
	testing.expect(t, strings.has_prefix(k.e.current.path, "git://show/"))
	testing.expect(t, strings.has_suffix(k.e.current.path, "?sub/a.txt"))

	// '-' from show -> log(sub/a.txt) -> log(sub) -> log(repo) -> status(repo).
	testkit.press(&k, "-")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("git://log%s?sub/a.txt", repo))
	testkit.press(&k, "-")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("git://log%s?sub", repo))
	sub_log := testkit.text(&k)
	testing.expect(t, strings.contains(sub_log, "*  [staged]    1 change"))
	testing.expect(t, strings.contains(sub_log, "*  [unstaged]  1 change"))
	testkit.press(&k, "-")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("git://log%s", repo))
	testkit.press(&k, "-")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("git://status%s", repo))

	// 3. gs from directory buffer sub/: folder status without inline diff.
	testkit.open(&k, fmt.tprintf("%s/sub", repo))
	testkit.press(&k, "gs")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("git://status%s?sub", repo))
	dir_txt := testkit.text(&k)
	testing.expect(t, strings.contains(dir_txt, "M  sub/a.txt"))
	testing.expect(t, strings.contains(dir_txt, "M  sub/b.txt"))
	testing.expect(t, !strings.contains(dir_txt, "other/c.txt"))
	testing.expect(t, !strings.contains(dir_txt, "[diff]"))
}

@(test)
discard_tracked_and_trash_untracked :: proc(t: ^testing.T) {
	repo := init_repo(t, "git-discard")
	defer testkit.discard(repo)

	testkit.write(t, repo, "hello.txt", "dirty content\n")
	testkit.write(t, repo, "junk.txt", "throw away\n")

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.open(&k, fmt.tprintf("git://status%s", repo))
	// Remove both entries from [unstaged].
	replace_doc(&k, "# branch: main\n# log\n\n[commit]\n\n[staged]\n\n[unstaged]\n")
	testkit.press(&k, ":w\r")
	testing.expect(t, k.e.consent.active)
	plan := consent_text(&k)
	testing.expect(t, strings.contains(plan, "discard  hello.txt"))
	testing.expect(t, strings.contains(plan, "trash    junk.txt"))
	testkit.press(&k, "y")

	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, testkit.content(repo, "hello.txt"), "line 1\nline 2\nline 3\nline 4\n")
	testing.expect_value(t, testkit.content(repo, "junk.txt"), "<none>")
}

@(test)
diff_hunk_follow_and_parent :: proc(t: ^testing.T) {
	repo := init_repo(t, "git-diff")
	defer testkit.discard(repo)

	testkit.write(t, repo, "hello.txt", "line 1\nline 2\nline 3 changed\nline 4\n")

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.open(&k, fmt.tprintf("git://status%s", repo))
	file_row := find_line(testkit.text(&k), "hello.txt")
	testing.expect(t, file_row >= 0, "hello.txt in status")
	editor.move(k.e.current, rope.line_start(k.e.current.text, file_row))
	testkit.press(&k, "\r")

	expected_diff := fmt.tprintf("git://diff/unstaged%s?hello.txt", repo)
	testing.expect_value(t, k.e.current.path, expected_diff)

	// Jump from the '+line 3 changed' line in diff directly to hello.txt line 3 (0-based 2).
	added_row := find_line(testkit.text(&k), "+line 3 changed")
	testing.expect(t, added_row >= 0, "added line in diff")
	// Nothing can be deleted above it, which would lead it elsewhere.
	testkit.press(&k, "ggdd")
	testing.expect(t, k.e.message.error, "a diff is read-only")
	testing.expect_value(t, find_line(testkit.text(&k), "+line 3 changed"), added_row)
	editor.move(k.e.current, rope.line_start(k.e.current.text, added_row))
	testkit.press(&k, "\r")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("%s/hello.txt", repo))
	testing.expect_value(t, rope.line_of(k.e.current.text, k.e.current.view.cursor), 2)

	// From diff, '-' returns to the scoped status for that file.
	testkit.open(&k, expected_diff)
	testkit.press(&k, "-")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("git://status%s?hello.txt", repo))
}

@(test)
log_show_and_parent_chain :: proc(t: ^testing.T) {
	repo := init_repo(t, "git-log")
	defer testkit.discard(repo)

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.open(&k, fmt.tprintf("%s/hello.txt", repo))
	testkit.press(&k, ":Glog\r")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("git://log%s?hello.txt", repo))

	commit_row := find_line(testkit.text(&k), "initial commit")
	testing.expect(t, commit_row >= 0, "initial commit in log")
	editor.move(k.e.current, rope.line_start(k.e.current.text, commit_row))
	testkit.press(&k, "\r")
	testing.expect(t, strings.has_prefix(k.e.current.path, "git://show/"), "Enter opens git://show")
	testing.expect(t, strings.contains(testkit.text(&k), "initial commit"))

	// '-' from show -> log(hello.txt) -> log(repo) -> status(repo).
	testkit.press(&k, "-")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("git://log%s?hello.txt", repo))
	testkit.press(&k, "-")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("git://log%s", repo))
	testkit.press(&k, "-")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("git://status%s", repo))
}

@(test)
branches_create_rename_switch_delete :: proc(t: ^testing.T) {
	repo := init_repo(t, "git-branches")
	defer testkit.discard(repo)

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.open(&k, fmt.tprintf("%s/hello.txt", repo))
	testkit.press(&k, ":Gbranch\r")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("git://branches%s", repo))

	// Create and switch to 'feat'.
	orig := testkit.text(&k)
	without_star, _ := strings.replace(orig, "* main", "  main", 1, context.temp_allocator)
	replace_doc(&k, fmt.tprintf("%s* feat\n", without_star))
	testkit.press(&k, ":w\r")
	testing.expect(t, k.e.consent.active)
	testkit.press(&k, "y")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, git_exec(t, repo, {"branch", "--show-current"}), "feat")

	// Rename 'feat' to 'feat2'.
	cur := testkit.text(&k)
	renamed, _ := strings.replace(cur, "* feat", "* feat2", 1, context.temp_allocator)
	replace_doc(&k, renamed)
	testkit.press(&k, ":w\r")
	testkit.press(&k, "y")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, git_exec(t, repo, {"branch", "--show-current"}), "feat2")

	// Switch back to 'main' and delete 'feat2'.
	cur2 := testkit.text(&k)
	b := strings.builder_make(context.temp_allocator)
	rest := cur2
	for line in strings.split_lines_iterator(&rest) {
		if strings.contains(line, "feat2") do continue
		if strings.contains(line, "  main") {
			replaced, _ := strings.replace(line, "  main", "* main", 1, context.temp_allocator)
			fmt.sbprintln(&b, replaced)
		} else {
			fmt.sbprintln(&b, line)
		}
	}
	replace_doc(&k, strings.to_string(b))
	testkit.press(&k, ":w\r")
	testkit.press(&k, "y")
	testing.expect(t, !k.e.message.error, k.e.message.text)
	testing.expect_value(t, git_exec(t, repo, {"branch", "--show-current"}), "main")
	testing.expect(t, !strings.contains(git_exec(t, repo, {"branch", "--list"}), "feat2"))
}

@(test)
error_paths_fail_loudly :: proc(t: ^testing.T) {
	non_repo := testkit.scratch(t, "git-nonrepo")
	defer testkit.discard(non_repo)
	testkit.write(t, non_repo, "a.txt", "hi\n")

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	testkit.open(&k, fmt.tprintf("%s/a.txt", non_repo))
	testkit.press(&k, ":G\r")
	testing.expect(t, k.e.message.error, "error outside git repo")

	repo := init_repo(t, "git-errors")
	defer testkit.discard(repo)
	testkit.open(&k, fmt.tprintf("git://status%s", repo))

	// Commit with nothing staged fails loudly.
	replace_doc(&k, "# branch: main\n# log\n\n[commit]\nempty commit\n\n[staged]\n\n[unstaged]\n")
	testkit.press(&k, ":w\r")
	testing.expect(t, k.e.message.error)
	testing.expect(t, strings.contains(k.e.message.text, "Nothing staged"))
}

@(test)
esc_dismisses_git_and_directory_buffers :: proc(t: ^testing.T) {
	repo := init_repo(t, "git-esc")
	defer testkit.discard(repo)

	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)

	file_path := fmt.tprintf("%s/hello.txt", repo)
	testkit.open(&k, file_path)

	// gs -> Esc closes git status and returns to hello.txt.
	testkit.press(&k, "gs")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("git://status%s?hello.txt", repo))
	testkit.press(&k, "\x1b")
	testing.expect_value(t, k.e.current.path, file_path)

	// gh -> Esc closes git history and returns to hello.txt.
	testkit.press(&k, "gh")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("git://log%s?hello.txt", repo))
	testkit.press(&k, "\x1b")
	testing.expect_value(t, k.e.current.path, file_path)

	// '-' -> Esc closes directory buffer and returns to hello.txt.
	testkit.press(&k, "-")
	testing.expect_value(t, k.e.current.path, repo)
	testkit.press(&k, "\x1b")
	testing.expect_value(t, k.e.current.path, file_path)

	// Esc leaving Insert mode inside gs does not close gs; bare Esc with unsaved changes refuses.
	testkit.press(&k, "gs")
	testkit.press(&k, "ix\x1b")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("git://status%s?hello.txt", repo))
	testkit.press(&k, "\x1b")
	testing.expect(t, k.e.message.error, "refuses to dismiss modified git buffer")
	testing.expect_value(t, k.e.current.path, fmt.tprintf("git://status%s?hello.txt", repo))
}
