package splits_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:rope"
import "tzt:testkit"

@(private = "file")
row_raw :: proc(k: ^testkit.Kit, row: int) -> string {
	editor.draw(&k.e)
	s := &k.e.display
	b := strings.builder_make(context.temp_allocator)
	for &cell in s.next[row * s.columns:(row + 1) * s.columns] {
		if cell.size > 0 do strings.write_bytes(&b, cell.text[:cell.size])
	}
	return strings.trim_right_space(strings.to_string(b))
}

@(test)
single_pane_renders_unchanged :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k, 8, 30)
	defer testkit.stop(&k)
	testkit.put(&k, "hello\nworld")

	testing.expect_value(t, editor.pane_count(&k.e), 1)
	testing.expect_value(t, editor.text_rows(&k.e), 6)
	testing.expect_value(t, row_raw(&k, 0), "  1 hello")
	testing.expect_value(t, row_raw(&k, 1), "  2 world")
	testing.expect(t, !strings.contains(row_raw(&k, 0), "│"))
}

@(test)
vsp_and_sp_commands_and_separators :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k, 11, 21) // text_rows = 9, cols = 21 => left=10, sep=1, right=10
	defer testkit.stop(&k)
	testkit.put(&k, "alpha\nbeta")

	testkit.press(&k, ":vsp\r")
	testing.expect_value(t, editor.pane_count(&k.e), 2)
	testing.expect_value(t, editor.flow(&k.e, k.e.current).width, 10 - 4) // gutter is 4 ("  1 ")

	r0 := row_raw(&k, 0)
	testing.expect(t, strings.contains(r0, "│"), "vertical split draws separator")
	// Separator cell at col 10 has border style.
	sep_cell := k.e.display.next[0 * 21 + 10]
	testing.expect_value(t, string(sep_cell.text[:sep_cell.size]), "│")
	testing.expect_value(t, sep_cell.style, k.e.theme.border)

	// Horizontal split on the right pane (9 rows -> top=4, sep=1, bottom=4).
	testkit.press(&k, ":sp\r")
	testing.expect_value(t, editor.pane_count(&k.e), 3)
	r4 := row_raw(&k, 4)
	testing.expect(t, strings.contains(r4, "─"), "horizontal split draws separator")
	hsep_cell := k.e.display.next[4 * 21 + 11]
	testing.expect_value(t, string(hsep_cell.text[:hsep_cell.size]), "─")
	testing.expect_value(t, hsep_cell.style, k.e.theme.border)
}

@(test)
vsp_with_file_and_ctrl_w_navigation :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "splits-nav")
	defer testkit.discard(dir)
	p1 := fmt.tprintf("%s/one.txt", dir)
	p2 := fmt.tprintf("%s/two.txt", dir)
	testkit.write(t, dir, "one.txt", "first file\nline two")
	testkit.write(t, dir, "two.txt", "second file\nline b")

	k: testkit.Kit
	testkit.start(&k, 12, 40)
	defer testkit.stop(&k)

	testkit.open(&k, p1)
	d1 := k.e.current

	testkit.press(&k, fmt.tprintf(":vsp %s\r", p2))
	testing.expect_value(t, editor.pane_count(&k.e), 2)
	d2 := k.e.current
	testing.expect_value(t, d2.path, p2)
	testing.expect(t, d1 != d2)

	// Cursor is in right pane (col >= 20).
	editor.draw(&k.e)
	testing.expect(t, k.e.display.cursor.column >= 20, "cursor in active right pane")

	// Move focus left via Ctrl-w h and right via Ctrl-l (direct pane nav).
	testkit.press(&k, "\x17h")
	testing.expect_value(t, k.e.current, d1)
	editor.draw(&k.e)
	testing.expect(t, k.e.display.cursor.column < 20, "cursor moved to left pane")

	// Move focus right via Ctrl-l, then back left via Ctrl-h (CSI u).
	testkit.press(&k, "\x0c")
	testing.expect_value(t, k.e.current, d2)
	testkit.press(&k, "\x1b[104;5u")
	testing.expect_value(t, k.e.current, d1)
	testkit.press(&k, "\x17l")
	testing.expect_value(t, k.e.current, d2)

	// Split horizontally via Ctrl-w s, then navigate up/down with Ctrl-w k / Ctrl-w j.
	testkit.press(&k, "\x17s")
	testing.expect_value(t, editor.pane_count(&k.e), 3)
	testkit.press(&k, "j") // move cursor in bottom-right pane
	testing.expect_value(t, rope.line_of(k.e.current.text, k.e.current.view.cursor), 1)
	testkit.press(&k, "\x17k") // top-right pane still has cursor on line 0
	testing.expect_value(t, rope.line_of(k.e.current.text, k.e.current.view.cursor), 0)
	testkit.press(&k, "\x17j") // back to bottom-right pane
	testing.expect_value(t, rope.line_of(k.e.current.text, k.e.current.view.cursor), 1)

	// Close active pane with Ctrl-w q.
	testkit.press(&k, "\x17q")
	testing.expect_value(t, editor.pane_count(&k.e), 2)

	// Create another split with Ctrl-w v, then :only (and Ctrl-w o).
	testkit.press(&k, "\x17v")
	testing.expect_value(t, editor.pane_count(&k.e), 3)
	testkit.press(&k, "\x17o")
	testing.expect_value(t, editor.pane_count(&k.e), 1)

	// Closing the last pane fails cleanly without removing it.
	testkit.press(&k, "\x17c")
	testing.expect_value(t, editor.pane_count(&k.e), 1)
	testing.expect(t, k.e.message.error)
}

@(test)
closing_shared_document_updates_all_panes_safely :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "splits-close-doc")
	defer testkit.discard(dir)
	p1 := fmt.tprintf("%s/a.txt", dir)
	p2 := fmt.tprintf("%s/b.txt", dir)
	testkit.write(t, dir, "a.txt", "aaa\n")
	testkit.write(t, dir, "b.txt", "bbb\n")

	k: testkit.Kit
	testkit.start(&k, 12, 40)
	defer testkit.stop(&k)

	testkit.open(&k, p1)
	da := k.e.current
	testkit.open(&k, p2)
	db := k.e.current

	// Show db in two panes (left and right), and also a third pane.
	testkit.press(&k, ":vsp\r")
	testkit.press(&k, ":sp\r")
	testing.expect_value(t, editor.pane_count(&k.e), 3)

	// Close db while all 3 panes point to it; every pane must switch to da safely.
	testing.expect(t, editor.close_document(&k.e, db))
	testing.expect_value(t, k.e.current, da)

	// Navigating and drawing all 3 panes must not touch freed db.
	editor.draw(&k.e)
	testkit.press(&k, "\x17h")
	testing.expect_value(t, k.e.current, da)
	editor.draw(&k.e)
	testkit.press(&k, "\x17l")
	testing.expect_value(t, k.e.current, da)
	editor.draw(&k.e)
	testkit.press(&k, "\x17k")
	testing.expect_value(t, k.e.current, da)
	editor.draw(&k.e)
}

@(test)
resize_and_equalize_panes :: proc(t: ^testing.T) {
	k: testkit.Kit
	testkit.start(&k, 22, 41) // 20 text rows, 41 cols
	defer testkit.stop(&k)

	// Vertical split: left=20, sep=1, right=20 (active is right).
	testkit.press(&k, "\x17v")
	initial_w := k.e.active_pane.pane.rect.cols
	testing.expect_value(t, initial_w, 20)

	// Grow active right pane by default step (4 cols).
	testkit.press(&k, "\x17>")
	wider_w := k.e.active_pane.pane.rect.cols
	testing.expect(t, wider_w > initial_w, "Ctrl-w > widens active pane")

	// Shrink with explicit count (6 cols).
	testkit.press(&k, "6\x17<")
	narrower_w := k.e.active_pane.pane.rect.cols
	testing.expect(t, narrower_w < wider_w, "count Ctrl-w < narrows active pane")

	// Horizontal split inside right pane: top=10, sep=1, bottom=9 (active is bottom).
	testkit.press(&k, "\x17s")
	initial_h := k.e.active_pane.pane.rect.rows
	testkit.press(&k, "\x17+")
	taller_h := k.e.active_pane.pane.rect.rows
	testing.expect(t, taller_h > initial_h, "Ctrl-w + makes active pane taller")

	testkit.press(&k, "\x17-")
	testing.expect(t, k.e.active_pane.pane.rect.rows < taller_h, "Ctrl-w - makes active pane shorter")

	// Equalize resets all splits to 0.5.
	testkit.press(&k, "\x17=")
	testing.expect_value(t, k.e.active_pane.pane.rect.cols, 20)
	testing.expect_value(t, k.e.active_pane.pane.rect.rows, initial_h)
}
