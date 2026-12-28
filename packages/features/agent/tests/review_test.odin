package agent_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import "tzt:disk"
import "tzt:editor"
import "tzt:testkit"

@(private)
till_asked :: proc(s: ^Stage, loc := #caller_location) -> string {
	ok := till_true(s, proc(s: ^Stage, _: string) -> bool {return s.e.consent.active}, "a plan", loc)
	if !ok do return ""
	return string(plan_of(s))
}

@(private)
plan_of :: proc(s: ^Stage) -> []u8 {
	d := editor.Document{}
	d.text = s.e.consent.plan
	return transmute([]u8)words(&d)
}

// The lines 1 to count, some of them with other text.
@(private)
numbered :: proc(count: int, other: ..string) -> string {
	b := strings.builder_make(context.temp_allocator)
	next: for i in 1 ..= count {
		for text in other {
			number, _, rest := strings.partition(text, "=")
			if number == fmt.tprint(i) {
				fmt.sbprintf(&b, "%s\n", rest)
				continue next
			}
		}
		fmt.sbprintf(&b, "%d\n", i)
	}
	return strings.to_string(b)
}

@(private)
mode_of :: proc(s: ^Stage, name: string) -> posix.mode_t {
	info, _ := disk.look(fmt.tprintf("%s/%s", s.dir, name))
	return info.st_mode & {.IRUSR, .IWUSR, .IXUSR, .IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH}
}

@(test)
hunks_are_taken_back :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-review", `
def turn(text):
    if text == "again": put("b.txt", "later\n"); return "end_turn"
    lines = [f"{i}\n" for i in range(1, 41)]
    lines[4] = "five\n"; lines[29] = "thirty\nand more\n"
    put("a.txt", "".join(lines)); put("new.txt", "made\n")
    return "end_turn"
`)
	defer end(&s)
	testkit.write(t, s.dir, "a.txt", numbered(40))
	testkit.write(t, s.dir, "staged.txt", "s\n")
	git(&s, "add", "staged.txt")
	index := testkit.content(s.dir, ".git/index")
	head := git(&s, "status", "--porcelain")
	say(&s, "go")
	over(&s)
	has(&s, words(talk(&s)), "[2 files changed. :agent-review shows it, :agent-undo takes it back]\n")
	// Nothing of the person's repository moved.
	testing.expect(t, testkit.content(s.dir, ".git/index") == index, "the index was written")
	testing.expect_value(t, git(&s, "status", "--porcelain"), "A  staged.txt\n?? a.txt\n?? new.txt\n")
	testing.expect_value(t, head, "A  staged.txt\n?? a.txt\n")
	testing.expect_value(t, git(&s, "for-each-ref"), "")

	// The person goes on working elsewhere in the same file.
	mine := strings.concatenate({"mine\n", numbered(40, "5=five", "30=thirty\nand more", "20=twenty")}, context.temp_allocator)
	testkit.write(t, s.dir, "a.txt", mine)
	testkit.send(&s, ":agent-review\r")
	till_shown(&s, "agent://demo/review/1")
	review := words(s.e.current)
	has(&s, review, "=== 1. changed a.txt ===\n@@ -2,7 +2,7 @@\n 2\n 3\n 4\n-5\n+five\n 6\n 7\n 8\n@@ -27,7 +27,8 @@\n")
	has(&s, review, "=== 2. created new.txt ===\n@@ -0,0 +1,1 @@\n+made\n")

	testkit.send(&s, ":w\r")
	till_says(&s, "Nothing is deleted here")
	testkit.send(&s, "/+five\rdd:w\r") // half a hunk
	till_says(&s, "only whole hunks")
	testkit.send(&s, "ugg/=== 1\rdd:w\r")
	till_says(&s, "but not all below it")
	testkit.send(&s, "ugg/-2,7\r9dd:w\r")
	plan := till_asked(&s)
	has(&s, plan, "a.txt (1 hunk)")
	has_not(&s, plan, "new.txt")
	testkit.send(&s, "n")
	testing.expect_value(t, testkit.content(s.dir, "a.txt"), mine)
	testkit.send(&s, ":w\r")
	till_asked(&s)
	testkit.send(&s, "y")
	till_says(&s, "Took back changes in 1 file")
	testing.expect_value(t, testkit.content(s.dir, "a.txt"), strings.concatenate({"mine\n", numbered(40, "30=thirty\nand more", "20=twenty")}, context.temp_allocator))

	// The rest of the turn, after somebody wrote where the agent did.
	theirs := strings.concatenate({"mine\n", numbered(40, "30=thirty\nand less")}, context.temp_allocator)
	testkit.write(t, s.dir, "a.txt", theirs)
	testkit.send(&s, ":agent-undo\r")
	till_says(&s, "a.txt was changed since, where the agent changed it. Nothing was taken back")
	testing.expect_value(t, testkit.content(s.dir, "a.txt"), theirs)
	testing.expect_value(t, testkit.content(s.dir, "new.txt"), "made\n")

	testkit.write(t, s.dir, "a.txt", mine)
	testkit.send(&s, ":agent-undo\r")
	has(&s, till_asked(&s), "new.txt (created in that turn, goes to the trash)")
	testkit.send(&s, "y")
	till_says(&s, "Took back changes in 2 files")
	testing.expect_value(t, testkit.content(s.dir, "new.txt"), "<none>")
	testing.expect_value(t, testkit.content(s.dir, "a.txt"), strings.concatenate({"mine\n", numbered(40, "5=five", "20=twenty")}, context.temp_allocator))
	testkit.send(&s, ":agent-undo 1\r")
	has(&s, s.e.message.text, "taken back already")
	testing.expect(t, testkit.content(s.dir, ".git/index") == index, "the index was written")
}

@(test)
a_whole_turn_is_undone :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-undo", `
def turn(text):
    os.remove("gone.txt"); os.rename("old name.txt", "dir/new\tname.txt")
    put("bin", b"\x00new", "wb"); os.chmod("run.sh", 0o755)
    os.remove("link"); os.symlink("elsewhere", "link")
    os.remove("wasfile"); os.mkdir("wasfile"); put("wasfile/in", "x")
    put("crlf.txt", "a\r\nB\r\n"); put("noend.txt", "a\nb"); put("empty", "")
    os.remove("sub/tracked"); os.rmdir("sub"); os.symlink("dir", "sub")
    put("ignored.log", "agent")
    return "end_turn"
`)
	defer end(&s)
	write :: proc(s: ^Stage, name, text: string) {testkit.write(s.t, s.dir, name, text)}
	os.make_directory("dir")
	os.make_directory("sub")
	write(&s, ".gitignore", "*.log\n")
	write(&s, ".gitattributes", "*.txt text eol=crlf\n") // git add would change the bytes
	write(&s, "gone.txt", "it\n")
	write(&s, "old name.txt", "name\n")
	write(&s, "bin", "\x00old")
	write(&s, "run.sh", "true\n")
	os.chmod("run.sh", os.Permissions_Read_Write_All - os.Permissions{.Write_Group, .Write_Other})
	os.symlink("here", "link")
	write(&s, "wasfile", "file\n")
	write(&s, "crlf.txt", "a\r\nb\r\n")
	write(&s, "noend.txt", "a\nb\n")
	write(&s, "sub/tracked", "t\n")
	write(&s, "ignored.log", "mine")
	git(&s, "add", ".")
	git(&s, "commit", "-qm", "x")
	run := mode_of(&s, "run.sh")
	say(&s, "go")
	over(&s)
	testing.expect(t, mode_of(&s, "run.sh") != run)
	testkit.send(&s, ":agent-undo\r")
	plan := till_asked(&s)
	has(&s, plan, "gone.txt (deleted in that turn, comes back)")
	has(&s, plan, "run.sh (the mode)")
	testkit.send(&s, "y")
	till_says(&s, "Took back changes in")
	testing.expect_value(t, git(&s, "-c", "core.autocrlf=false", "diff", "HEAD", "--stat", "--", ":!*.txt"), "")
	testing.expect_value(t, git(&s, "status", "--porcelain", "--untracked-files=all", "--", ":!*.txt"), "")
	for pair in ([?][2]string{
		{"gone.txt", "it\n"}, {"old name.txt", "name\n"}, {"dir/new\tname.txt", "<none>"}, {"bin", "\x00old"},
		{"wasfile", "file\n"}, {"crlf.txt", "a\r\nb\r\n"}, {"noend.txt", "a\nb\n"}, {"empty", "<none>"}, {"sub/tracked", "t\n"},
		{"ignored.log", "agent"}, // not covered
	}) {
		testing.expect_value(t, testkit.content(s.dir, pair[0]), pair[1])
	}
	target, _ := os.read_link("link", context.temp_allocator)
	testing.expect_value(t, target, "here")
	testing.expect_value(t, mode_of(&s, "run.sh"), run)
}

@(test)
what_the_person_does_is_kept :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-mine", `
def turn(text):
    put("a.txt", "agent\n"); put("b.txt", "agent\n")
    say("ready\n"); until("go")
    return "end_turn"
`)
	defer end(&s)
	testkit.write(t, s.dir, "a.txt", "a\n")
	testkit.write(t, s.dir, "mine.txt", "m\n")
	testkit.open(&s, "mine.txt")
	mine := s.e.current
	say(&s, "go")
	till(&s, "ready")
	testkit.send(&s, ":agent-review\r")
	has(&s, s.e.message.text, "not over yet")
	editor.show(&s.e, mine)
	testkit.send(&s, "isaved \x1b:w\r")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return !editor.modified(s.e.current) && !s.e.current.saving}, "saved")
	tell(&s, "go")
	over(&s)
	editor.open(&s.e, "b.txt")
	till_true(&s, proc(s: ^Stage, _: string) -> bool {return strings.has_suffix(s.e.current.path, "b.txt")}, "b.txt")
	testkit.send(&s, "iunsaved \x1b:agent-undo\r")
	till_says(&s, "b.txt has unsaved changes in the editor. Nothing was taken back")
	testing.expect_value(t, testkit.content(s.dir, "a.txt"), "agent\n")
	editor.show(&s.e, editor.find_document(&s.e, fmt.tprintf("%s/b.txt", s.dir)))
	testkit.send(&s, "u:agent-undo\r")
	plan := till_asked(&s)
	has(&s, plan, "These were saved from tzt during that turn.")
	has(&s, plan, "/mine.txt\n")
	// Something changes between the plan and the yes.
	testkit.write(t, s.dir, "b.txt", "just now\n")
	testkit.send(&s, "y")
	till_says(&s, "b.txt was changed since. Nothing was taken back")
	testing.expect_value(t, testkit.content(s.dir, "a.txt"), "agent\n")
	testing.expect_value(t, testkit.content(s.dir, "b.txt"), "just now\n")
}

@(test)
all_or_nothing_is_taken_back :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-half", `
def turn(text):
    put("a.txt", "agent\n"); put("made.txt", "agent\n"); put("shut/z.txt", "agent\n")
    return "end_turn"
`)
	defer end(&s)
	os.make_directory("shut")
	testkit.write(t, s.dir, "a.txt", "a\n")
	testkit.write(t, s.dir, "shut/z.txt", "z\n")
	say(&s, "go")
	over(&s)
	posix.chmod("shut", {.IRUSR, .IXUSR})
	defer posix.chmod("shut", {.IRUSR, .IWUSR, .IXUSR})
	testkit.send(&s, ":agent-undo\r")
	till_asked(&s)
	testkit.send(&s, "y")
	till_says(&s, "Nothing was taken back")
	for name in ([?]string{"a.txt", "made.txt", "shut/z.txt"}) do testing.expect_value(t, testkit.content(s.dir, name), "agent\n")
}

@(test)
what_a_snapshot_does_not_cover :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-cover", `
def turn(text):
    put("module/file", "agent\n"); put("nested/file", "agent\n"); put("a.txt", "agent\n")
    return "end_turn"
`)
	defer end(&s)
	testkit.write(t, s.dir, "a.txt", "a\n")
	other := testkit.scratch(t, "agent-cover-other")
	defer testkit.discard(other)
	os.set_env("XDG_STATE_HOME", fmt.tprintf("%s-state", s.dir))
	testkit.write(t, other, "file", "theirs\n")
	git(&s, "-C", other, "init", "-q")
	git(&s, "-C", other, "add", ".")
	git(&s, "-C", other, "commit", "-qm", "x")
	git(&s, "submodule", "--quiet", "add", other, "module")
	git(&s, "clone", "-q", other, "nested")
	say(&s, "go")
	over(&s)
	text := words(talk(&s))
	has(&s, text, "[not covered by the snapshot: module/, it is a submodule]")
	has(&s, text, "[not covered by the snapshot: nested/, it is a repository of its own]")
	has(&s, text, "[1 file changed.")
	testkit.send(&s, ":agent-undo\r")
	till_asked(&s)
	testkit.send(&s, "y")
	till_says(&s, "Took back changes in 1 file")
	testing.expect_value(t, testkit.content(s.dir, "a.txt"), "a\n")
	testing.expect_value(t, testkit.content(s.dir, "module/file"), "agent\n")
}

@(test)
without_a_repository :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-norepo", `
def turn(text): put("a.txt", "agent\n"); return "end_turn"
`, repository = false)
	defer end(&s)
	say(&s, "go")
	over(&s)
	has(&s, words(talk(&s)), "[no snapshot: fatal: not a git repository")
	testkit.send(&s, ":agent-review\r")
	has(&s, s.e.message.text, "Turn 1 cannot be reviewed or undone: fatal: not a git repository")
	testkit.send(&s, ":agent-undo 7\r")
	has(&s, s.e.message.text, "demo has no turn 7")
}

// The keys never wait for a snapshot, however many files there are, and the
// next one reads only what changed.
@(test)
a_large_repository :: proc(t: ^testing.T) {
	s: Stage
	begin(t, &s, "agent-large", `
def turn(text): put("d0/f0", "agent\n"); return "end_turn"
`)
	defer end(&s)
	for i in 0 ..< 20 {
		os.make_directory(fmt.tprintf("d%d", i))
		for j in 0 ..< 100 do testkit.write(t, s.dir, fmt.tprintf("d%d/f%d", i, j), fmt.tprintf("%d %d\n", i, j))
	}
	begin := time.tick_now()
	say(&s, "go")
	testing.expect(t, time.tick_since(begin) < 500 * time.Millisecond, "a key waited")
	over(&s)
	has(&s, words(talk(&s)), "[1 file changed.")
}
