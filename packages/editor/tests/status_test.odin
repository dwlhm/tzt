package editor_tests

import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

@(private = "file")
STATUS_ROW :: 22

@(private = "file")
begin :: proc(k: ^testkit.Kit, columns: int) {
	testkit.start(k, 24, columns)
	k.e.status = proc(e: ^editor.Editor, s: ^editor.Status) {
		editor.status_add(s, .Left, {fg = 1}, "MODE ")
		editor.status_add(s, .Left, {fg = 2}, "%s", e.current.notice, shrink = true)
		editor.status_add(s, .Left, {fg = 3}, " [+]")
		editor.status_add(s, .Right, {fg = 4}, "main ")
		editor.status_add(s, .Right, {fg = 5}, "1:1")
	}
}

@(test)
status_parts_share_the_line :: proc(t: ^testing.T) {
	Case :: struct {
		columns: int,
		path:    string,
		want:    string,
	}
	cases := []Case {
		{30, "a.odin", "MODE a.odin [+]       main 1:1"},
		{23, "a.odin", "MODE a.odin [+]main 1:1"}, // to the last column
		{22, "a.odin", "MODE …odin [+]main 1:1"}, // the cut takes just what is missing
		{24, "", "MODE  [+]       main 1:1"},
		{15, "a.odin", "MODE a.odin [+]"}, // the right side would take more than half
		{10, "a.odin", "MODE … [+]"},
		{3, "a.odin", "MOD"},
	}
	for c in cases {
		k: testkit.Kit
		begin(&k, c.columns)
		defer testkit.stop(&k)
		editor.set_notice(k.e.current, c.path)
		testing.expect_value(t, testkit.row(&k, STATUS_ROW), c.want)
	}
}

@(test)
a_wide_path_keeps_its_end :: proc(t: ^testing.T) {
	k: testkit.Kit
	begin(&k, 40)
	defer testkit.stop(&k)
	editor.set_notice(k.e.current, strings.concatenate({strings.repeat("漢字/", 2000, context.temp_allocator), "end.txt"}, context.temp_allocator))
	got := testkit.row(&k, STATUS_ROW)
	testing.expect(t, strings.has_prefix(got, "MODE …"), got)
	testing.expect(t, k.e.display.next[STATUS_ROW * 40].style.fg == 1)
}

@(test)
the_status_line_says_what_goes_on :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	cell :: proc(k: ^testkit.Kit) -> editor.Style {
		editor.draw(&k.e)
		return k.e.display.next[STATUS_ROW * k.e.display.columns].style
	}
	testing.expect_value(t, testkit.row(&k, STATUS_ROW)[:14], " NORMAL  [new]")
	testing.expect_value(t, cell(&k), k.e.theme.mode_command)
	testkit.press(&k, "iab")
	testing.expect(t, strings.has_prefix(testkit.row(&k, STATUS_ROW), " INSERT  [new] [+]"))
	testing.expect_value(t, cell(&k), k.e.theme.mode_insert)
	testkit.press(&k, "\x1bv")
	testing.expect_value(t, cell(&k), k.e.theme.mode_visual)
	editor.set_place(k.e.current, "main")
	testing.expect(t, strings.has_suffix(testkit.row(&k, STATUS_ROW), "main  1 line  1:2"), testkit.row(&k, STATUS_ROW))
	editor.set_place(k.e.current, "")
	testing.expect(t, !strings.contains(testkit.row(&k, STATUS_ROW), "main"))
}
