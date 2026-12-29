package ex

// :commands and :keys, made from what is registered at that moment. Enter on a
// line puts its command in the command line, to be completed or just run.

import "core:fmt"
import "core:slice"
import "core:strings"
import "tzt:editor"

@(private)
Row :: struct {
	line:  string, // as in the document
	typed: string, // for the command line; "" when the line has no command
}

@(private)
COMMAND_WIDTH :: 22

@(private)
KEYS_WIDTH :: 12

@(private)
MODES_WIDTH :: 26

@(private)
_cmd_commands :: proc(e: ^editor.Editor, _: rawptr, _: string, _: bool) {
	names, _ := slice.map_keys(e.commands, context.temp_allocator)
	slice.sort(names)
	rows := new([dynamic]Row)
	for name in names {
		line := fmt.aprintf("%s%s", _padded(name, COMMAND_WIDTH), e.commands[name].description)
		append(rows, Row{line, fmt.aprintf("%s ", name)})
	}
	_show_rows(e, "[commands]", rows)
}

@(private)
_cmd_keys :: proc(e: ^editor.Editor, _: rawptr, _: string, _: bool) {
	Group :: struct {
		binding: editor.Key_Binding,
		modes:   [dynamic]string,
	}
	groups := make([dynamic]Group, context.temp_allocator)
	known := make(map[string]int, context.temp_allocator)
	for b in e.keymap.bindings {
		// What is the same in several modes is one line.
		name := fmt.tprintf("%d\x00%s\x00%s\x00%s\x00%s", b.kind, b.sequence, b.command, b.arguments, b.description)
		index, found := known[name]
		if !found {
			index = len(groups)
			known[name] = index
			append(&groups, Group{binding = b, modes = make([dynamic]string, context.temp_allocator)})
		}
		append(&groups[index].modes, b.mode)
	}

	rows := new([dynamic]Row)
	for group in groups {
		b := group.binding
		typed := ""
		meaning := b.description
		#partial switch b.kind {
		case .Command:
			arguments, _ := strings.replace_all(b.arguments, editor.COUNT, "", context.temp_allocator)
			typed = strings.trim_left_space(fmt.tprintf("%s %s", b.command, arguments))
			if b.command == COMMAND_LINE do typed = arguments // it is the command line
			meaning = fmt.tprintf("%s  (:%s)", b.description, strings.trim_space(typed))
		case .User:
			meaning = fmt.tprintf("your map to %s", b.arguments)
		}
		line := fmt.aprintf("%s%s%s", _padded(b.sequence, KEYS_WIDTH), _padded(_modes(group.modes[:]), MODES_WIDTH), meaning)
		append(rows, Row{line, strings.clone(typed)})
	}
	_show_rows(e, "[keys]", rows)
}

// _modes names modes, with one name for the three visual ones.
@(private)
_modes :: proc(modes: []string) -> string {
	all_visual := true
	for mode in editor.COMMAND_MODES[1:] do all_visual &&= slice.contains(modes, mode)
	shown := make([dynamic]string, context.temp_allocator)
	for mode in modes {
		if all_visual && (mode == editor.VISUAL_LINE || mode == editor.VISUAL_BLOCK) do continue
		append(&shown, mode)
	}
	return strings.join(shown[:], " ", context.temp_allocator)
}

@(private)
_padded :: proc(text: string, width: int) -> string {
	missing := max(width - strings.rune_count(text), 1)
	return strings.concatenate({text, strings.repeat(" ", missing, context.temp_allocator)}, context.temp_allocator)
}

// _show_rows takes ownership of rows.
@(private)
_show_rows :: proc(e: ^editor.Editor, name: string, rows: ^[dynamic]Row) {
	b := strings.builder_make(context.temp_allocator)
	for row, i in rows {
		if i > 0 do strings.write_byte(&b, '\n')
		strings.write_string(&b, row.line)
	}
	source := editor.Source {
		dismissable = true,
		forget      = proc(state: rawptr) {
			rows := (^[dynamic]Row)(state)
			for row in rows {
				delete(row.line)
				delete(row.typed)
			}
			delete(rows^)
			free(rows)
		},
		follow      = proc(state: rawptr, _, line: string, _: int) -> editor.Follow_Target {
			for row in (^[dynamic]Row)(state) do if row.line == line && row.typed != "" {
				return {command = COMMAND_LINE, arguments = row.typed}
			}
			return {}
		},
	}
	editor.new_scratch(e, name, source, rows, b.buf[:], draft = editor.READOUT)
}
