package session

// The saved form of a session: lines of text, so that it can be read and
// thrown away by hand.
//
//	tzt-session 1
//	directory /home/me/project
//	file 41 7 30 /home/me/project/main.odin       line, column in bytes, top line
//	split vertical 0.5                             its two halves follow
//	pane 0 41 7 30 active                          file 0, and its own position
//	pane 0 3 0 0
//	end 6c62272e07bb0142                           checksum of all lines above

import "core:fmt"
import "core:hash"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "tzt:disk"
import "tzt:editor"
import "tzt:rope"

@(private)
MAGIC :: "tzt-session"

@(private)
VERSION :: "1"

@(private)
SIZE_MAX :: 4 * 1024 * 1024

// DEPTH_MAX is how often a pane can have been split.
@(private)
DEPTH_MAX :: 64

@(private)
Place :: struct {
	line, column, top: int,
}

@(private)
File :: struct {
	path: string,
	at:   Place,
}

// Node is a split, whose first half is the next node, or a pane.
@(private)
Node :: struct {
	split, vertical: bool,
	ratio:           f32,
	second:          int,
	file:            int,
	at:              Place,
	active:          bool,
}

@(private)
Saved :: struct {
	raw:   string, // what was read; the paths are parts of it, or of documents
	files: [dynamic]File,
	nodes: [dynamic]Node, // the root comes first
}

@(private)
Found :: enum {
	None,
	Found,
	Damaged,
	Newer, // written by a tzt that knows more
}

@(private)
_free_saved :: proc(saved: ^Saved) {
	delete(saved.raw)
	delete(saved.files)
	delete(saved.nodes)
	saved^ = {}
}

@(private)
_place_of :: proc(d: ^editor.Document, view: editor.View) -> Place {
	line := rope.line_of(d.text, view.cursor)
	return {line, view.cursor - rope.line_start(d.text, line), rope.line_of(d.text, min(view.top, rope.length(d.text)))}
}

// _capture describes what is open now. Only what exists outside can be opened
// again.
@(private)
_capture :: proc(e: ^editor.Editor) -> (saved: Saved) {
	numbers := make(map[^editor.Document]int, context.temp_allocator)
	last: ^editor.Document
	for d in e.documents {
		if !filepath.is_abs(d.path) || strings.contains_any(d.path, "\n\r") do continue
		if d.source.stamp == nil || d.source.stamp(d.source_state) == 0 do continue
		numbers[d] = len(saved.files)
		append(&saved.files, File{d.path, _place_of(d, d.view)})
		if last == nil || d == e.previous do last = d
	}
	if last == nil do return
	if _has_file(e.root_pane, numbers) {
		_capture_node(e, &saved, e.root_pane, numbers)
	} else {
		append(&saved.nodes, Node{file = numbers[last], at = _place_of(last, last.view), active = true})
	}
	return
}

@(private)
_has_file :: proc(node: ^editor.Split_Node, numbers: map[^editor.Document]int) -> bool {
	if node.is_leaf do return node.pane.document in numbers
	return _has_file(node.first, numbers) || _has_file(node.second, numbers)
}

@(private)
_capture_node :: proc(e: ^editor.Editor, saved: ^Saved, node: ^editor.Split_Node, numbers: map[^editor.Document]int) {
	if node.is_leaf {
		d := node.pane.document
		active := node == e.active_pane
		append(&saved.nodes, Node{file = numbers[d], at = _place_of(d, d.view if active else node.pane.view), active = active})
		return
	}
	first, second := _has_file(node.first, numbers), _has_file(node.second, numbers)
	if !first || !second {
		_capture_node(e, saved, node.first if first else node.second, numbers)
		return
	}
	at := len(saved.nodes)
	append(&saved.nodes, Node{split = true, vertical = node.axis == .Vertical, ratio = node.ratio})
	_capture_node(e, saved, node.first, numbers)
	saved.nodes[at].second = len(saved.nodes)
	_capture_node(e, saved, node.second, numbers)
}

// _write is valid until the temporary memory is freed.
@(private)
_write :: proc(saved: ^Saved, directory: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "%s %s\ndirectory %s\n", MAGIC, VERSION, directory)
	for file in saved.files do fmt.sbprintf(&b, "file %d %d %d %s\n", file.at.line, file.at.column, file.at.top, file.path)
	for node in saved.nodes {
		if node.split {
			fmt.sbprintf(&b, "split %s %.4f\n", "vertical" if node.vertical else "horizontal", node.ratio)
		} else {
			fmt.sbprintf(&b, "pane %d %d %d %d%s\n", node.file, node.at.line, node.at.column, node.at.top, " active" if node.active else "")
		}
	}
	fmt.sbprintf(&b, "end %016x\n", hash.fnv64a(b.buf[:]))
	return strings.to_string(b)
}

@(private)
_path :: proc(directory: string) -> string {
	return fmt.tprintf("%s/%016x.session", disk.state_dir("session"), hash.fnv64a(transmute([]u8)directory))
}

// _store replaces the file as a whole, so with two of them ending at once the
// later one wins and neither is torn.
@(private)
_store :: proc(directory, bytes: string) -> string {
	folder := disk.state_dir("session")
	if err := os.make_directory_all(folder); err != nil && !os.is_dir(folder) {
		return fmt.aprintf("the session is not saved: %s: %v", folder, err)
	}
	// The names of files are nobody else's business.
	if posix.chmod(disk.c_path(folder), {.IRUSR, .IWUSR, .IXUSR}) != .OK do return disk.problem("the session is not saved")
	problem := disk.atomic_write(_path(directory), transmute([]u8)bytes, "session")
	defer delete(problem)
	return fmt.aprintf("the session is not saved: %s", problem) if problem != "" else ""
}

// _read finds the session of directory. problem is allocated, and "" unless it
// is .Damaged or .Newer.
@(private)
_read :: proc(directory: string) -> (saved: Saved, found: Found, problem: string) {
	path := _path(directory)
	info: posix.stat_t
	if posix.stat(disk.c_path(path), &info) != .OK {
		if posix.errno() == .ENOENT do return {}, .None, ""
		return {}, .Damaged, disk.problem(path)
	}
	if !posix.S_ISREG(info.st_mode) || info.st_size > SIZE_MAX do return {}, .Damaged, fmt.aprintf("%s is not a session", path)
	raw, err := os.read_entire_file(path, context.allocator)
	if err != nil do return {}, .Damaged, fmt.aprintf("%s: %v", path, err)
	saved.raw = string(raw)
	found = _parse(&saved, directory)
	#partial switch found {
	case .Damaged:
		problem = fmt.aprintf("%s is damaged; the next one replaces it", path)
	case .Newer:
		problem = fmt.aprintf("%s is from a newer tzt", path)
	}
	return
}

@(private)
_parse :: proc(saved: ^Saved, directory: string) -> Found {
	rest := saved.raw
	head, _ := strings.split_lines_iterator(&rest)
	magic, _, version := strings.partition(head, " ")
	if magic != MAGIC do return .Damaged
	if version != VERSION {
		number, ok := strconv.parse_uint(version, 10)
		return .Newer if ok && number > 1 else .Damaged
	}
	end := strings.last_index(saved.raw, "\nend ")
	if end < 0 || saved.raw[end + 1:] != fmt.tprintf("end %016x\n", hash.fnv64a(transmute([]u8)saved.raw[:end + 1])) do return .Damaged
	rest = saved.raw[len(head) + 1:end + 1]
	about, _ := strings.split_lines_iterator(&rest)
	if about != fmt.tprintf("directory %s", directory) do return .Damaged

	for strings.has_prefix(rest, "file ") {
		line, _ := strings.split_lines_iterator(&rest)
		numbers, path, ok := _numbers(line[len("file "):], 3)
		if !ok || !filepath.is_abs(path) do return .Damaged
		append(&saved.files, File{path, {numbers[0], numbers[1], numbers[2]}})
	}
	if !_parse_node(saved, &rest, 0) || rest != "" do return .Damaged
	return .Found
}

@(private)
_parse_node :: proc(saved: ^Saved, rest: ^string, depth: int) -> bool {
	line := strings.split_lines_iterator(rest) or_return
	kind, _, about := strings.partition(line, " ")
	node: Node
	switch kind {
	case "pane":
		numbers, state := _numbers(about, 4) or_return
		node.file, node.at = numbers[0], {numbers[1], numbers[2], numbers[3]}
		node.active = state == "active"
		if node.file >= len(saved.files) || state != "" && !node.active do return false
		append(&saved.nodes, node)
		return true
	case "split":
		if depth >= DEPTH_MAX do return false
		axis, _, ratio := strings.partition(about, " ")
		node.split, node.vertical = true, axis == "vertical"
		if !node.vertical && axis != "horizontal" do return false
		node.ratio = strconv.parse_f32(ratio) or_return
		if !(node.ratio > 0 && node.ratio < 1) do return false
		at := len(saved.nodes)
		append(&saved.nodes, node)
		_parse_node(saved, rest, depth + 1) or_return
		saved.nodes[at].second = len(saved.nodes)
		return _parse_node(saved, rest, depth + 1)
	}
	return false
}

// _numbers takes count numbers off the start of text.
@(private)
_numbers :: proc(text: string, count: int) -> (numbers: [4]int, rest: string, ok: bool) {
	rest = text
	for i in 0 ..< count {
		field, _, after := strings.partition(rest, " ")
		number := strconv.parse_uint(field, 10) or_return
		// Positions of a text that is larger than any memory are no positions.
		if number > 1 << 48 do return
		numbers[i], rest = int(number), after
	}
	return numbers, rest, true
}
