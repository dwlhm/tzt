package splits

// Split window commands (:sp, :vsp, :only, pane navigation and closing).

import "core:strconv"
import "core:strings"
import "tzt:editor"

@(private)
Dir_Cmd :: struct {
	name, help: string,
	dx, dy:     int,
}

@(private)
Resize_Cmd :: struct {
	name, help:   string,
	axis:         editor.Split_Axis,
	default_step: int,
	sign:         int,
}

@(private)
RESIZES := [?]Resize_Cmd {
	{"pane-wider", "make the pane wider", .Vertical, 4, 1},
	{"pane-narrower", "make the pane narrower", .Vertical, 4, -1},
	{"pane-taller", "make the pane taller", .Horizontal, 2, 1},
	{"pane-shorter", "make the pane shorter", .Horizontal, 2, -1},
}

@(private)
DIRS := [?]Dir_Cmd {
	{"pane-left", "pane on the left", -1, 0},
	{"pane-down", "pane below", 0, 1},
	{"pane-up", "pane above", 0, -1},
	{"pane-right", "pane on the right", 1, 0},
}

add :: proc(e: ^editor.Editor) {
	hsplit := editor.Command{description = "split one above the other, and open a file in it", run = proc(e: ^editor.Editor, _: rawptr, args: string, _: bool) {
		_split_with(e, false, args)
	}}
	vsplit := editor.Command{description = "split side by side, and open a file in it", run = proc(e: ^editor.Editor, _: rawptr, args: string, _: bool) {
		_split_with(e, true, args)
	}}
	editor.add_command(e, "sp", hsplit)
	editor.add_command(e, "split", hsplit)
	editor.add_command(e, "vsp", vsplit)
	editor.add_command(e, "vsplit", vsplit)
	editor.add_command(e, "only", {description = "close the other panes", run = proc(e: ^editor.Editor, _: rawptr, _: string, _: bool) {
		editor.only_pane(e)
	}})
	for &d in DIRS {
		editor.add_command(e, d.name, {
			description = d.help,
			data        = &d,
			run         = proc(e: ^editor.Editor, data: rawptr, _: string, _: bool) {
				dir := (^Dir_Cmd)(data)
				editor.focus_direction(e, dir.dx, dir.dy)
			},
		})
	}
	editor.add_command(e, "pane-close", {description = "close the pane", run = proc(e: ^editor.Editor, _: rawptr, _: string, _: bool) {
		if !editor.close_pane(e) do editor.fail(e, "Cannot close the last pane")
	}})
	for &r in RESIZES do editor.add_command(e, r.name, {run = _resize_cmd, data = &r, description = r.help})
	editor.add_command(e, "pane-equal", {description = "make all panes the same size", run = proc(e: ^editor.Editor, _: rawptr, _: string, _: bool) {
		editor.equalize_panes(e)
	}})
	for key in KEYS do editor.add_key(e, editor.NORMAL, key.keys, key.command, key.arguments, key.help)
	for key in DIRECT_KEYS do for mode in editor.COMMAND_MODES do editor.add_key(e, mode, key[0], key[1], "", key[2])
}

// Without the prefix, in Normal mode and with a selection.
@(private)
DIRECT_KEYS := [?][3]string {
	{"<C-h>", "pane-left", "pane on the left"},
	{"<C-j>", "pane-down", "pane below"},
	{"<C-k>", "pane-up", "pane above"},
	{"<C-l>", "pane-right", "pane on the right"},
}

@(private)
KEYS := [?]struct {
	keys, command, arguments, help: string,
} {
	{"<C-w>v", "vsplit", "", "split side by side"},
	{"<C-w>s", "split", "", "split one above the other"},
	{"<C-w>h", "pane-left", "", "pane on the left"},
	{"<C-w><Left>", "pane-left", "", "pane on the left"},
	{"<C-w>j", "pane-down", "", "pane below"},
	{"<C-w><Down>", "pane-down", "", "pane below"},
	{"<C-w>k", "pane-up", "", "pane above"},
	{"<C-w><Up>", "pane-up", "", "pane above"},
	{"<C-w>l", "pane-right", "", "pane on the right"},
	{"<C-w><Right>", "pane-right", "", "pane on the right"},
	{"<C-w>q", "pane-close", "", "close the pane"},
	{"<C-w>c", "pane-close", "", "close the pane"},
	{"<C-w>o", "only", "", "close the other panes"},
	{"<C-w>>", "pane-wider", editor.COUNT, "wider"},
	{"<C-w><lt>", "pane-narrower", editor.COUNT, "narrower"},
	{"<C-w>+", "pane-taller", editor.COUNT, "taller"},
	{"<C-w>-", "pane-shorter", editor.COUNT, "shorter"},
	{"<C-w>=", "pane-equal", "", "panes of the same size"},
}

@(private)
_resize_cmd :: proc(e: ^editor.Editor, data: rawptr, args: string, _: bool) {
	rc := (^Resize_Cmd)(data)
	step := rc.default_step
	if n, ok := strconv.parse_int(strings.trim_space(args), 10); ok && n > 0 do step = n
	editor.resize_pane(e, rc.axis, rc.sign * step)
}

@(private)
_split_with :: proc(e: ^editor.Editor, vertical: bool, args: string) {
	editor.split(e, vertical)
	if path := strings.trim_space(args); path != "" {
		editor.open(e, path)
	}
}
