package markup

// Sequence diagrams: who says what to whom, from top to bottom.

import "core:fmt"
import "core:strings"
import "tzt:editor"

@(private)
Person :: struct {
	id, label: string,
	center:    int,
	wide:      int,
}

@(private)
Event_Kind :: enum {
	Message,
	Note,
	Open, // a block, like a loop
	Part, // another part of it
	Close,
}

@(private)
Event :: struct {
	kind:       Event_Kind,
	from, to:   int, // people; for a note those it is over, or beside
	side:       int, // of a note: -1 left of from, 1 right of it, 0 over
	start, end: Head,
	dotted:     bool,
	word, text: string, // word: what kind of block
	lines:      []string, // text, as wide as there is room
	wide:       int,
}

@(private)
ARROWS := []struct {
	text:       string,
	start, end: Head,
	dotted:     bool,
} {
	// Each before those that are a part of it.
	{"<<-->>", .Arrow, .Arrow, true},
	{"<<->>", .Arrow, .Arrow, false},
	{"-->>", .None, .Arrow, true},
	{"->>", .None, .Arrow, false},
	{"--x", .None, .Cross, true},
	{"--)", .None, .Arrow, true},
	{"-->", .None, .None, true},
	{"-x", .None, .Cross, false},
	{"-)", .None, .Arrow, false},
	{"->", .None, .None, false},
}

@(private)
PEOPLE_MAX :: 20
@(private)
EVENTS_MAX :: 200

@(private)
_sequence :: proc(statements: []Statement, theme: editor.Theme, limits: Limits) -> (canvas: Canvas, problem: string) {
	people := make([dynamic]Person, context.temp_allocator)
	events := make([dynamic]Event, context.temp_allocator)
	numbered := false
	number, depth, deepest := 0, 0, 0
	for s in statements {
		word, _, rest := strings.partition(s.text, " ")
		switch word {
		case "participant", "actor":
			id, _, label := strings.partition(rest, " as ")
			index := _person(&people, strings.trim_space(id))
			if label != "" do people[index].label = _one_line(label)
			continue
		case "autonumber":
			numbered = true
			continue
		case "activate", "deactivate":
			continue // the thickness of a line
		case "Note", "note":
			event, ok := _read_note(&people, rest)
			if !ok do return {}, _not_understood(s)
			append(&events, event)
			continue
		case "loop", "alt", "opt", "par", "critical", "break", "rect":
			depth += 1
			deepest = max(deepest, depth)
			text := "" if word == "rect" else _one_line(rest) // that has a colour
			append(&events, Event{kind = .Open, word = word, text = text})
			continue
		case "else", "and", "option", "end":
			if depth == 0 do return {}, _not_understood(s)
			append(&events, Event{kind = .Close if word == "end" else .Part, word = word, text = _one_line(rest)})
			if word == "end" do depth -= 1
			continue
		}
		event, ok := _read_message(&people, s.text)
		if !ok do return {}, _not_understood(s)
		if numbered {
			number += 1
			event.text = fmt.tprintf("%d. %s", number, event.text)
		}
		append(&events, event)
	}
	if len(people) == 0 do return {}, NOTHING
	if len(people) > PEOPLE_MAX || len(events) > EVENTS_MAX do return {}, TOO_LARGE
	if depth > 0 do return {}, "a block has no end"

	// Texts take more rows where there are too few columns.
	margin := deepest * BLOCK_INDENT
	columns := 0
	for width in ([]int{48, 32, 20, 12}) {
		columns = _stand(people[:], events[:], margin, width)
		if columns <= limits.columns do break
	}
	if columns > limits.columns do return {}, TOO_WIDE
	return _draw_sequence(people[:], events[:], columns, theme, limits)
}

@(private)
BLOCK_INDENT :: 2

@(private)
_person :: proc(people: ^[dynamic]Person, id: string) -> int {
	for person, i in people do if person.id == id do return i
	append(people, Person{id = id, label = id})
	return len(people) - 1
}

// _read_note reads "over A,B: text", "left of A: text" and "right of A: text".
@(private)
_read_note :: proc(people: ^[dynamic]Person, text: string) -> (event: Event, ok: bool) {
	where_, colon, words := strings.partition(text, ":")
	if colon == "" do return
	where_ = strings.trim_space(where_)
	event.kind = .Note
	event.text = _label_text(words)
	names: string
	switch {
	case strings.has_prefix(where_, "over "): names = where_[len("over "):]
	case strings.has_prefix(where_, "left of "): names, event.side = where_[len("left of "):], -1
	case strings.has_prefix(where_, "right of "): names, event.side = where_[len("right of "):], 1
	case: return
	}
	first, comma, second := strings.partition(names, ",")
	first, second = strings.trim_space(first), strings.trim_space(second)
	if first == "" || comma != "" && (second == "" || event.side != 0) do return
	event.from = _person(people, first)
	event.to = event.from if comma == "" else _person(people, second)
	if event.from > event.to do event.from, event.to = event.to, event.from
	return event, true
}

@(private)
_read_message :: proc(people: ^[dynamic]Person, text: string) -> (event: Event, ok: bool) {
	names, _, words := strings.partition(text, ":")
	for at in 0 ..< len(names) do for arrow in ARROWS {
		if !strings.has_prefix(names[at:], arrow.text) do continue
		from := strings.trim_space(names[:at])
		// Plus and minus say who is active.
		to := strings.trim_space(strings.trim_left(names[at + len(arrow.text):], "+-"))
		if from == "" || to == "" do return
		event = {kind = .Message, start = arrow.start, end = arrow.end, dotted = arrow.dotted, text = _label_text(words)}
		event.from = _person(people, from)
		event.to = _person(people, to)
		return event, true
	}
	return
}

// _stand gives everybody a place with room for what is said between them, in
// texts of at most width columns. It returns how many columns that takes.
@(private)
_stand :: proc(people: []Person, events: []Event, margin, width: int) -> (columns: int) {
	for &event in events do if event.kind == .Message || event.kind == .Note {
		event.lines, event.wide = _wrapped(event.text, width)
	}
	for &person, i in people {
		person.wide = editor.cells_of(person.label) + 4
		person.center = margin + person.wide / 2
		if i > 0 {
			before := people[i - 1]
			person.center = before.center + before.wide - before.wide / 2 + 2 + person.wide / 2
		}
		for event in events {
			lo, hi := min(event.from, event.to), max(event.from, event.to)
			need := event.wide + 4
			switch {
			case event.kind != .Message && event.kind != .Note: continue
			case event.kind == .Note && event.side < 0:
				if lo == i do person.center = max(person.center, (people[i - 1].center if i > 0 else margin) + need)
			case lo == hi && (event.kind == .Message || event.side > 0): // to the right of it
				if lo == i - 1 do person.center = max(person.center, people[lo].center + need + SELF_WIDTH)
			case lo == hi: // over one
				if lo == i do person.center = max(person.center, (people[i - 1].center if i > 0 else margin) + need / 2 + 1)
				if lo == i - 1 do person.center = max(person.center, people[lo].center + need / 2 + 1)
			case hi == i:
				person.center = max(person.center, people[lo].center + need)
			}
		}
		columns = max(columns, person.center - person.wide / 2 + person.wide)
	}
	for event in events do if event.kind == .Message || event.kind == .Note {
		center := people[max(event.from, event.to)].center
		if event.from == event.to do switch {
		case event.kind == .Message || event.side > 0: columns = max(columns, center + SELF_WIDTH + event.wide + 2)
		case event.side == 0: columns = max(columns, center + event.wide / 2 + 3)
		}
	}
	return
}

// Columns of the line from somebody to themselves.
@(private)
SELF_WIDTH :: 4

@(private)
_draw_sequence :: proc(people: []Person, events: []Event, columns: int, theme: editor.Theme, limits: Limits) -> (canvas: Canvas, problem: string) {
	HEAD :: 3
	rows := HEAD + 1
	for event in events do switch event.kind {
	case .Message: rows += max(len(event.lines), 2) if event.from == event.to else len(event.lines) + 1
	case .Note: rows += len(event.lines)
	case .Open, .Part, .Close: rows += 1
	}
	if rows > limits.rows do return {}, TOO_TALL
	columns := columns
	depth := 0
	for event in events {
		if event.kind == .Open do depth += 1
		if event.word != "" {
			columns = max(columns, min(depth * BLOCK_INDENT + editor.cells_of(event.word) + editor.cells_of(event.text) + 3, limits.columns))
		}
		if event.kind == .Close do depth -= 1
	}

	canvas = _canvas(rows, columns, theme.faint)
	c := &canvas
	for person, i in people {
		item := Item{lines = {person.label}}
		_draw_node(c, Node{shape = .Box}, item, 0, person.center - person.wide / 2, person.wide, theme)
		for row in HEAD ..< rows do _stroke(c, row, person.center, {.Up, .Down}, .Dotted, i + 1)
	}
	row := HEAD
	blocks := make([dynamic]int, context.temp_allocator) // the rows where they start
	for event in events {
		first := row
		switch event.kind {
		case .Message:
			from, to := people[event.from].center, people[event.to].center
			weight := Weight.Dotted if event.dotted else .Normal
			sign := _sign(event.end, to > from)
			if event.from == event.to {
				row += max(len(event.lines), 2)
				corner := from + SELF_WIDTH - 1
				line := "┄┄" if event.dotted else "──"
				_write(c, first, from, strings.concatenate({"├", line, "╮"}, context.temp_allocator), theme.faint)
				for between in first + 1 ..< row - 1 do _write(c, between, corner, "│", theme.faint)
				_write(c, row - 1, from + 1, strings.concatenate({line, "╯"}, context.temp_allocator), theme.faint)
				if sign != "" do _write(c, row - 1, from, _sign(event.end, false), theme.theirs)
				for text, i in event.lines do _write(c, first + i, corner + 2, text, theme.strong)
				continue
			}
			row += len(event.lines) + 1
			lo, hi := min(from, to), max(from, to)
			for text, i in event.lines {
				if text != "" do _write(c, first + i, lo + 1 + (hi - lo - editor.cells_of(text)) / 2, text, theme.strong)
			}
			for column in lo + 1 ..< hi {
				// It passes over the lines of those between.
				_write(c, row - 1, column, LINES[weight][transmute(u8)Sides{.Left, .Right}], theme.faint)
			}
			_write(c, row - 1, from, "├" if to > from else "┤", theme.faint)
			_write(c, row - 1, to, "┤" if to > from else "├", theme.faint)
			// Heads are inside of the lines that they come to.
			near := 1 if to > from else -1
			_replace(c, row - 1, to - near, sign, theme.theirs)
			_replace(c, row - 1, from + near, _sign(event.start, to < from), theme.theirs)
		case .Note:
			row += len(event.lines)
			lo, hi := people[event.from].center, people[event.to].center
			column := (lo + hi) / 2 - event.wide / 2 - 1
			if event.side < 0 do column = lo - event.wide - 3
			if event.side > 0 do column = lo + 2
			for text, i in event.lines {
				free := event.wide - editor.cells_of(text)
				_write(c, first + i, max(column, 0), strings.concatenate({" ", text, _repeat(" ", free + 1)}, context.temp_allocator), theme.popup)
			}
		case .Open, .Part, .Close:
			row += 1
			if event.kind == .Open do append(&blocks, first)
			column := (len(blocks) - 1) * BLOCK_INDENT
			sign: string
			switch event.kind {
			case .Open: sign = "┌ "
			case .Part: sign = "├ "
			case .Close: sign = "└ "
			case .Message, .Note:
			}
			_write(c, first, column, sign, theme.keyword)
			_write(c, first, column + 2, event.word, theme.keyword)
			if event.text != "" {
				_write(c, first, column + 3 + editor.cells_of(event.word), event.text, theme.comment)
			}
			if event.kind == .Close {
				for between in blocks[len(blocks) - 1] + 1 ..< first do _write(c, between, column, "│", theme.keyword)
				pop(&blocks)
			}
		}
	}
	return
}

@(private)
_sign :: proc(head: Head, right: bool) -> string {
	switch head {
	case .None:
	case .Arrow: return "▶" if right else "◀"
	case .Circle: return "○"
	case .Cross: return "×"
	}
	return ""
}

// _replace puts text over the last text that was written at that place.
@(private)
_replace :: proc(c: ^Canvas, row, column: int, text: string, style: editor.Style) {
	if text == "" do return
	#reverse for &label in c.labels do if label.row == row && label.column == column {
		label.text, label.style = text, style
		return
	}
}
