package splits

// Split window commands (:sp, :vsp, :only, pane navigation and closing).

import "core:strconv"
import "core:strings"
import "tzt:editor"

@(private)
Dir_Cmd :: struct {
	name:   string,
	dx, dy: int,
}

@(private)
Resize_Cmd :: struct {
	name:         string,
	axis:         editor.Split_Axis,
	default_step: int,
	sign:         int,
}

@(private)
RESIZES := [?]Resize_Cmd {
	{"pane-wider", .Vertical, 4, 1},
	{"pane-narrower", .Vertical, 4, -1},
	{"pane-taller", .Horizontal, 2, 1},
	{"pane-shorter", .Horizontal, 2, -1},
}

@(private)
DIRS := [?]Dir_Cmd {
	{"pane-left", -1, 0},
	{"pane-down", 0, 1},
	{"pane-up", 0, -1},
	{"pane-right", 1, 0},
}

add :: proc(e: ^editor.Editor) {
	hsplit := editor.Command{run = proc(e: ^editor.Editor, _: rawptr, args: string, _: bool) {
		_split_with(e, false, args)
	}}
	vsplit := editor.Command{run = proc(e: ^editor.Editor, _: rawptr, args: string, _: bool) {
		_split_with(e, true, args)
	}}
	editor.add_command(e, "sp", hsplit)
	editor.add_command(e, "split", hsplit)
	editor.add_command(e, "vsp", vsplit)
	editor.add_command(e, "vsplit", vsplit)
	editor.add_command(e, "only", {run = proc(e: ^editor.Editor, _: rawptr, _: string, _: bool) {
		editor.only_pane(e)
	}})
	for &d in DIRS {
		editor.add_command(e, d.name, {
			data = &d,
			run  = proc(e: ^editor.Editor, data: rawptr, _: string, _: bool) {
				dir := (^Dir_Cmd)(data)
				editor.focus_direction(e, dir.dx, dir.dy)
			},
		})
	}
	editor.add_command(e, "pane-close", {run = proc(e: ^editor.Editor, _: rawptr, _: string, _: bool) {
		if !editor.close_pane(e) do editor.fail(e, "Cannot close the last pane")
	}})
	for &r in RESIZES do editor.add_command(e, r.name, {run = _resize_cmd, data = &r})
	editor.add_command(e, "pane-equal", {run = proc(e: ^editor.Editor, _: rawptr, _: string, _: bool) {
		editor.equalize_panes(e)
	}})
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
