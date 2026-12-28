package project

// Saving [grep] writes the lines that were edited in it back to their files.
// It runs on a thread of its own, and nothing is written unless every file is
// still as the search found it.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "tzt:disk"
import "tzt:editor"
import "tzt:rope"

@(private)
Change :: struct {
	match: int, // in Search.matches
	text:  string,
}

@(private)
Rewrite :: struct {
	file:    int, // in Search.files
	changes: [dynamic]Change,
	content: []u8, // of the whole file
}

// save keeps what it needs in temporary memory, which ends with its thread.
@(private)
save :: proc(s: ^editor.Save) -> editor.Save_Status {
	search := (^Search)(s.state)
	if search == nil {
		s.message = strings.clone("Nothing to save")
		return .Failed
	}
	if sync.atomic_load(&search.searching) {
		s.message = strings.clone("Results are still coming in: wait for the end, or stop with Esc, and save again")
		return .Failed
	}
	changes, problem := _changes(search, string(rope.read(s.text, 0, make([]u8, rope.length(s.text), context.temp_allocator))))
	if problem != "" {
		s.message = strings.clone(problem)
		return .Failed
	}
	if len(changes) == 0 {
		s.message = strings.clone("No changes")
		return .Saved
	}

	rewrites := make([dynamic]Rewrite, context.temp_allocator)
	at := make(map[int]int, context.temp_allocator)
	plan := strings.builder_make(context.temp_allocator)
	for change, i in changes {
		match := search.matches[change.match]
		if match.file not_in at {
			at[match.file] = len(rewrites)
			append(&rewrites, Rewrite{file = match.file, changes = make([dynamic]Change, context.temp_allocator)})
		}
		append(&rewrites[at[match.file]].changes, change)
		if i > 0 do strings.write_byte(&plan, '\n')
		fmt.sbprintf(&plan, "%s:%d: %s -> %s", search.files[match.file].path, match.line, match.text, change.text)
	}
	for &rewrite in rewrites do if problem = _prepare(search, &rewrite, s.unsaved); problem != "" {
		s.message = fmt.aprintf("%s; nothing was written", problem)
		return .Failed
	}
	if s.agreed != strings.to_string(plan) {
		s.plan = strings.clone(strings.to_string(plan))
		return .Needs_Consent
	}

	for rewrite, i in rewrites {
		file := &search.files[rewrite.file]
		problem = _file_problem(search, file^, s.unsaved)
		if problem == "" {
			written := disk.atomic_write(_real_file(search.root, file.path), rewrite.content, "grep")
			if written != "" {
				problem = strings.clone(written, context.temp_allocator)
				delete(written)
			} else {
				editor.note_written(s, _real_file(search.root, file.path))
			}
		}
		if problem != "" {
			s.message = fmt.aprintf("%s; %d of %d files were written", problem, i, len(rewrites))
			return .Failed
		}
		info, _ := disk.look(_real_file(search.root, file.path))
		file.identity = disk.identity(info)
		for change in rewrite.changes {
			match := &search.matches[change.match]
			delete(match.text)
			match.text = strings.clone(change.text)
		}
	}
	s.message = fmt.aprintf("Updated %d lines in %d files", len(changes), len(rewrites))
	return .Saved
}

// _changes returns the lines of text that differ from what was found. A line
// that was removed is not a change, but one that is no result is a mistake.
@(private)
_changes :: proc(search: ^Search, text: string) -> (changes: [dynamic]Change, problem: string) {
	Key :: struct {
		path: string,
		line: int,
	}
	context.allocator = context.temp_allocator
	known := make(map[Key]int)
	for match, i in search.matches do known[{search.files[match.file].path, match.line}] = i
	seen := make(map[int]string)
	changes = make([dynamic]Change)
	rest := text
	number := 0
	for line in strings.split_iterator(&rest, "\n") {
		number += 1
		if strings.trim_space(line) == "" do continue
		index := -1
		place: Place
		for at := 0; index < 0; at = place.next {
			place = _next_place(line, at) or_break
			index = known[{place.path, place.line}] or_else -1
		}
		if index < 0 do return nil, fmt.tprintf("Line %d of the list is not a result any more: keep the path and the number; nothing was written", number)
		match := search.matches[index]
		if earlier, again := seen[index]; again && earlier != place.text {
			return nil, fmt.tprintf("%s:%d is in the list twice, with different text; nothing was written", place.path, place.line)
		} else if again {
			continue
		}
		seen[index] = place.text
		if place.text == match.text do continue
		if match.cut do return nil, fmt.tprintf("%s:%d is too long to be changed in the list; nothing was written", place.path, place.line)
		append(&changes, Change{index, place.text})
	}
	return changes, ""
}

// _file_problem tells why file must not be written, or "".
@(private)
_file_problem :: proc(search: ^Search, file: File, unsaved: []string) -> string {
	full := _real_file(search.root, file.path)
	info, there := disk.look(full)
	if !there do return fmt.tprintf("%s disappeared", file.path)
	if disk.named(info, unsaved) do return fmt.tprintf("%s is open with unsaved changes", file.path)
	if disk.identity(info) != file.identity do return fmt.tprintf("%s was changed since the search (search again)", file.path)
	return ""
}

// _prepare makes the new content of a file and returns a problem, or "".
@(private)
_prepare :: proc(search: ^Search, rewrite: ^Rewrite, unsaved: []string) -> string {
	file := search.files[rewrite.file]
	if problem := _file_problem(search, file, unsaved); problem != "" do return problem
	data, err := os.read_entire_file(_real_file(search.root, file.path), context.temp_allocator)
	if err != nil do return fmt.tprintf("%s cannot be read", file.path)
	wanted := make(map[int]Change, context.temp_allocator)
	for change in rewrite.changes do wanted[search.matches[change.match].line] = change

	out := strings.builder_make(context.temp_allocator)
	rest := string(data)
	for number := 1; len(rest) > 0; number += 1 {
		end := strings.index_byte(rest, '\n')
		line := rest if end < 0 else rest[:end]
		body := strings.trim_suffix(line, "\r")
		if change, ok := wanted[number]; ok {
			if body != search.matches[change.match].text do break
			delete_key(&wanted, number)
			strings.write_string(&out, change.text)
			strings.write_string(&out, line[len(body):])
		} else {
			strings.write_string(&out, line)
		}
		if end < 0 do break
		strings.write_byte(&out, '\n')
		rest = rest[end + 1:]
	}
	if len(wanted) > 0 do return fmt.tprintf("%s is not what the search found (search again)", file.path)
	rewrite.content = out.buf[:]
	return ""
}
