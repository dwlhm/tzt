package markup

// Lines that hold nothing but a picture, "![label](address)", shown as that
// picture. Nothing is fetched: an address can carry what somebody wants to know.

import "core:fmt"
import "core:path/filepath"
import "core:strings"
import "tzt:editor"

// KEPT starts the address of a picture that is in no file, see
// editor.Pictures.keep.
KEPT :: "picture:"

// _picture_line takes line apart if it holds nothing but a picture.
@(private)
_picture_line :: proc(text: string, line: Line) -> (label, address: string, ok: bool) {
	if !is_short(line) do return
	body := strings.trim_space(text[line.start:line.end])
	if !strings.has_prefix(body, "![") do return
	label_end, close, found := _link(body, 1, len(body))
	// A picture without a label is one as well, but not a link.
	if !found && strings.has_prefix(body, "![](") && strings.has_suffix(body, ")") do label_end, close, found = 2, len(body), true
	if !found || close != len(body) do return
	return body[2:label_end], body[label_end + 2:close - 1], true
}

// put_picture shows line index as a picture, if it holds nothing else. Until
// that is ready, and when it never is, the line says what it stands for.
put_picture :: proc(out: ^Out, text: string, line: Line, index: int, look: Look) -> bool {
	label, address, ok := _picture_line(text, line)
	if !ok do return false
	theme := look.theme
	frame := put_frame(out, look, index, "", "", {})
	put_inline(out, text, theme, line.start, line.end, {}, true)
	if look.pictures.show == nil do return true
	columns := look.width - editor.cells_of(look.indent)
	room := editor.figure_room(text[line.start:line.end])
	if label != "" do room -= 1 // for the label below it
	view: editor.Picture_View
	path, problem := _picture_path(address, look.base)
	if problem == "" {
		view = look.pictures.show(look.pictures.data, look.document, path, columns, room)
		problem = view.problem
	}
	if problem != "" do frame.behind, frame.behind_style = strings.concatenate({" · ", problem}, context.temp_allocator), theme.faint
	if !view.ready do return true

	runs := make([dynamic]editor.Decor_Run, context.temp_allocator)
	rows := view.rows
	row := -1
	for run in view.runs {
		if run.row != row do append(&runs, editor.Decor_Run{run.row, look.indent, {}})
		row = run.row
		append(&runs, run)
	}
	if label != "" {
		append(&runs, editor.Decor_Run{rows, strings.concatenate({look.indent, "▣ ", label}, context.temp_allocator), theme.faint})
		rows += 1
	}
	append(&out.figures, editor.Decor_Figure{index, index, rows, runs[:]})
	return true
}

// _picture_path returns the file that address names, seen from the directory
// base, or why there is none.
@(private)
_picture_path :: proc(address, base: string) -> (path, problem: string) {
	name := strings.trim_space(address)
	if strings.has_prefix(name, "<") && strings.has_suffix(name, ">") {
		name = name[1:len(name) - 1]
	} else if title := strings.index(name, " \""); title >= 0 && strings.has_suffix(name, "\"") {
		name = strings.trim_space(name[:title])
	}
	if name == "" do return "", "no address"
	if strings.contains(name, "://") || strings.has_prefix(name, "//") do return "", "not downloaded"
	if strings.has_prefix(name, KEPT) do return name, ""
	name = _plain_address(name)
	if strings.index_byte(name, 0) >= 0 do return "", "not a path"
	if filepath.is_abs(name) do return name, ""
	joined, _ := filepath.join({base, name}, context.temp_allocator)
	return joined, ""
}

// address_of writes path as an address that nothing in it can end.
address_of :: proc(path: string, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	for c in transmute([]u8)path {
		switch c {
		case 0 ..= ' ', '%', '(', ')', '<', '>', '\\', '"', ':', 0x7f: fmt.sbprintf(&b, "%%%02X", c)
		case: strings.write_byte(&b, c)
		}
	}
	return strings.to_string(b)
}

// _plain_address is the reverse. A "%" that stands for nothing stays.
@(private)
_plain_address :: proc(address: string) -> string {
	digit :: proc(c: u8) -> int {
		switch c {
		case '0' ..= '9': return int(c - '0')
		case 'a' ..= 'f': return int(c - 'a') + 10
		case 'A' ..= 'F': return int(c - 'A') + 10
		}
		return -1
	}
	b := strings.builder_make(context.temp_allocator)
	for i := 0; i < len(address); i += 1 {
		c := address[i]
		if c == '%' && i + 2 < len(address) {
			high, low := digit(address[i + 1]), digit(address[i + 2])
			if high >= 0 && low >= 0 {
				c = u8(high << 4 | low)
				i += 2
			}
		}
		strings.write_byte(&b, c)
	}
	return strings.to_string(b)
}
