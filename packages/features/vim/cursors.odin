package vim

// Several cursors. Each key works at every one of them, as one change. The
// cursor of the view and v.anchor are the one added last; the others are kept
// here. Commands that make no sense at several places work with that one alone.

import "core:slice"
import "core:strings"
import "tzt:buffer"
import "tzt:editor"
import "tzt:glyph"
import "tzt:keys"
import "tzt:layout"
import "tzt:rope"

// CURSORS_MAX keeps a key press with all of them well below a frame.
@(private)
CURSORS_MAX :: 200

// NEEDLE_MAX is the longest selection that is looked for again.
@(private)
NEEDLE_MAX :: 4096

@(private)
CURSORS_LAYER :: "cursors"

@(private)
Caret :: struct {
	at, anchor:    int, // anchor: the other end of its selection, or at
	wanted_column: int,
	column_known:  bool,
}

@(private)
Many :: struct {
	on:       bool, // since Ctrl-n; there may be only one yet
	document: u64,
	version:  u64, // of the document: cursors do not follow changes of others
	whole:    bool, // the first was a word: only whole words match
	others:   [dynamic]Caret, // in the order they were added
}

// What several cursors refuse, instead of doing it at one of them.
@(private)
ONE_CURSOR_ONLY :: bit_set[Act; u128]{
	.Paste, .Paste_Before, .Join, .Toggle_Case, .Toggle_Comment, .Replace, .Repeat, .Open_Below, .Open_Above,
	.Shift_Left, .Shift_Right, .Filter, .Surround, .Play,
}

@(private)
_many_drop :: proc(v: ^Vim) {
	v.many.on = false
	clear(&v.many.others)
}

// _many_check drops the other cursors when the text is not the one they were
// in any more.
@(private)
_many_check :: proc(e: ^editor.Editor, v: ^Vim) {
	m := &v.many
	if !m.on do return
	d := e.current
	alone := len(m.others) == 0 && v.mode != .Visual
	if alone || d.id != m.document || d.version != m.version || v.mode == .Visual_Line || v.mode == .Visual_Block do _many_drop(v)
}

@(private)
_one_only :: proc(e: ^editor.Editor) {
	editor.fail(e, "That is for one cursor (Esc leaves the others)")
}

// _carets returns every cursor, that of the view last.
@(private)
_carets :: proc(e: ^editor.Editor, v: ^Vim) -> []Caret {
	view := &e.current.view
	carets := make([]Caret, len(v.many.others) + 1, context.temp_allocator)
	copy(carets, v.many.others[:])
	carets[len(carets) - 1] = {view.cursor, v.anchor if v.mode == .Visual else view.cursor, view.wanted_column, view.column_known}
	return carets
}

@(private)
_go_to :: proc(e: ^editor.Editor, v: ^Vim, caret: Caret) {
	view := &e.current.view
	view.cursor, view.wanted_column, view.column_known = caret.at, caret.wanted_column, caret.column_known
	v.anchor = caret.anchor
}

// _set_carets makes carets the cursors, the last one that of the view. Those
// that touch the same character become one.
@(private)
_set_carets :: proc(e: ^editor.Editor, v: ^Vim, carets: []Caret) {
	Place :: struct {
		first, last, index: int,
	}
	t := text_of(e)
	places := make([]Place, len(carets), context.temp_allocator)
	for &caret, i in carets {
		if v.mode == .Normal {
			line := line_of(&t, caret.at)
			start, end := layout.text_start(t.flow, line), line_end(&t, line)
			if end > start do end = glyph.prev(t.flow.text, end)
			caret.at = clamp(caret.at, start, end)
		}
		if v.mode != .Visual do caret.anchor = caret.at
		places[i] = {min(caret.at, caret.anchor), max(caret.at, caret.anchor), i}
	}
	slice.sort_by(places, proc(a, b: Place) -> bool {return a.first < b.first})
	gone := make([]bool, len(carets), context.temp_allocator)
	current := places[0]
	for place in places[1:] {
		if place.first > current.last {
			current = place
			continue
		}
		// The one added later goes on, over both.
		kept := max(current.index, place.index)
		gone[min(current.index, place.index)] = true
		current = {current.first, max(current.last, place.last), kept}
		caret := &carets[kept]
		if caret.at < caret.anchor do caret.at, caret.anchor = current.first, current.last
		else do caret.anchor, caret.at = current.first, current.last
	}
	clear(&v.many.others)
	for caret, i in carets[:len(carets) - 1] do if !gone[i] do append(&v.many.others, caret)
	_go_to(e, v, carets[len(carets) - 1])
	v.many.document, v.many.version = e.current.id, e.current.version
}

// _many_type makes one change of typings, one for each caret. Where they
// overlap, the one that starts first has it.
@(private)
_many_type :: proc(e: ^editor.Editor, v: ^Vim, carets: []Caret, typings: []Typing) {
	Item :: struct {
		using typing: Typing,
		index:        int,
	}
	items := make([]Item, len(typings), context.temp_allocator)
	for typing, i in typings do items[i] = {typing, i}
	slice.sort_by(items, proc(a, b: Item) -> bool {return a.start < b.start || a.start == b.start && a.end < b.end})
	ordered := make([]Typing, len(items), context.temp_allocator)
	reached, grown, main := 0, 0, 0
	for item, i in items {
		typing := item.typing
		typing.start = max(typing.start, reached)
		typing.end = max(typing.end, typing.start)
		reached = typing.end
		ordered[i] = typing
		carets[item.index] = {at = typing.start + grown + typing.cursor}
		grown += len(typing.text) - (typing.end - typing.start)
		if item.index == len(items) - 1 do main = i
	}
	if _apply_typing(e, ordered, main) do _set_carets(e, v, carets)
}

// _cursor_key is Ctrl-n, or q and Q while there are several cursors.
@(private)
_cursor_key :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, act: Act) {
	defer _reset(v)
	d := e.current
	m := &v.many
	if act != .Cursor_Add && !m.on do return
	#partial switch v.mode {
	case .Normal:
		_many_drop(v)
		cursor := d.view.cursor
		start, end, _, ok := object(t, d.path, cursor, 'w', false)
		if !ok || class_at(t, cursor, false) != .Word {
			editor.fail(e, "No word under the cursor")
			return
		}
		_set_mode(e, v, .Visual)
		v.anchor = start
		editor.move(d, glyph.prev(d.text, end))
		m.on, m.whole, m.document, m.version = true, true, d.id, d.version
		return
	case .Visual_Line, .Visual_Block:
		_cursor_lines(e, v, t)
		return
	}
	if act == .Cursor_Drop {
		if len(m.others) == 0 {
			_many_drop(v)
			_set_mode(e, v, .Normal)
			return
		}
		_go_to(e, v, pop(&m.others))
		_say_cursors(e, m)
		return
	}
	if !m.on do m^ = {on = true, document = d.id, version = d.version, others = m.others}
	if act == .Cursor_Add && len(m.others) + 1 >= CURSORS_MAX {
		editor.fail(e, "At most %d cursors", CURSORS_MAX)
		return
	}
	carets := _carets(e, v)
	at, size, ok := _next_match(e, t, carets, m.whole)
	if !ok do return
	if act == .Cursor_Add do append(&m.others, carets[len(carets) - 1])
	v.anchor = at
	editor.move(d, glyph.prev(d.text, at + size))
	_say_cursors(e, m)
}

@(private)
_say_cursors :: proc(e: ^editor.Editor, m: ^Many) {
	count := len(m.others) + 1
	editor.say(e, "%d %s", count, "cursor" if count == 1 else "cursors")
}

// _cursor_lines puts a cursor on each line of the selection: on what a block
// takes of it, or on all but its indentation. Lines without any have none.
@(private)
_cursor_lines :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text) {
	d := e.current
	block := _block(e, v, t)
	here := line_of(t, d.view.cursor)
	carets := make([dynamic]Caret, context.temp_allocator)
	main := 0
	for line := block.first; line <= block.last; {
		start, end := first_nonblank(t, line), line_end(t, line)
		if v.mode == .Visual_Block do start, end = _block_range(t, block, line)
		if start < end {
			if len(carets) >= CURSORS_MAX {
				editor.fail(e, "At most %d cursors", CURSORS_MAX)
				return
			}
			if line == here do main = len(carets)
			append(&carets, Caret{at = glyph.prev(d.text, end), anchor = start})
		}
		below := layout.lines_from(t.flow, line, 1)
		if below <= line do break
		line = below
	}
	if len(carets) == 0 {
		editor.fail(e, "Nothing is selected")
		return
	}
	slice.swap(carets[:], main, len(carets) - 1)
	_set_mode(e, v, .Visual)
	v.many.on, v.many.whole = true, false
	_set_carets(e, v, carets[:])
	_say_cursors(e, &v.many)
}

// _next_match finds the text the last caret selects behind it, or from the
// start of the document on, where no caret is yet.
@(private)
_next_match :: proc(e: ^editor.Editor, t: ^Text, carets: []Caret, whole: bool) -> (at, size: int, ok: bool) {
	CHUNK :: 64 * 1024
	text := t.flow.text
	length := rope.length(text)
	main := carets[len(carets) - 1]
	first := min(main.at, main.anchor)
	from := after(t, max(main.at, main.anchor))
	size = from - first
	if size == 0 || size > NEEDLE_MAX {
		editor.fail(e, "Nothing is selected" if size == 0 else "The selection is too long to look for")
		return
	}
	needle := string(rope.read(text, first, make([]u8, size, context.temp_allocator)))
	bounded := whole && _is_whole(t, first, from)
	buf := make([]u8, CHUNK + size, context.temp_allocator)
	left := SCAN_MAX
	for part in ([2][2]int{{from, length}, {0, from}}) {
		for pos := part[0]; pos < part[1]; pos += CHUNK {
			if left <= 0 {
				editor.fail(e, "No other match in the next %d KiB", SCAN_MAX >> 10)
				return 0, 0, false
			}
			left -= CHUNK
			read := string(rope.read(text, pos, buf[:min(CHUNK + size - 1, length - pos)]))
			search: for i := 0; i < len(read); i += 1 {
				found := strings.index(read[i:], needle)
				if found < 0 do break
				i += found
				at = pos + i
				if bounded && !_is_whole(t, at, at + size) do continue
				for caret in carets do if at <= max(caret.at, caret.anchor) && at + size > min(caret.at, caret.anchor) do continue search
				return at, size, true
			}
		}
	}
	editor.fail(e, "No other match")
	return 0, 0, false
}

// _is_whole tells whether no word goes on over the ends of [start, end).
@(private)
_is_whole :: proc(t: ^Text, start, end: int) -> bool {
	if start > 0 && class_at(t, glyph.prev(t.flow.text, start), false) == .Word do return false
	return class_at(t, end, false) != .Word
}

// _many_act does act at every cursor. It returns false when the cursor of the
// view, by then the only one, is to do it the usual way. c is the character
// that f, i( and the like waited for.
@(private)
_many_act :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, act: Act, c: rune = 0) -> bool {
	if !v.many.on do return false
	if act in ONE_CURSOR_ONLY && len(v.many.others) > 0 {
		_one_only(e)
		_reset(v)
		return true
	}
	visual := v.mode == .Visual
	carets := _carets(e, v)
	operator := v.operator
	act := act
	#partial switch act {
	case .Delete, .Change, .Yank:
		if !visual do return false // waits for what
		operator = _operator_of(act)
	case .Delete_Character, .Delete_Before, .Delete_Rest:
		operator = 'd'
	case .Substitute, .Change_Rest, .Change_Line:
		operator = 'c'
	case .Yank_Line:
		operator = 'y'
	case .Whole_Lines, .Find, .Find_Back, .Till, .Till_Back:
	case .Inside, .Around:
		if visual {
			_many_insert(e, v, t, carets, .Insert_At_Start if act == .Inside else .Append_At_End)
			return true
		}
	case .Insert, .Append, .Insert_At_Start, .Append_At_End:
		_many_insert(e, v, t, carets, act)
		return true
	case .Visual:
		_set_mode(e, v, .Normal if visual else .Visual)
		_set_carets(e, v, carets)
		_reset(v)
		return true
	case .Other_End:
		for &caret in carets do caret.at, caret.anchor = caret.anchor, caret.at
		_set_carets(e, v, carets)
		_reset(v)
		return true
	case .Next_Line:
		_many_drop(v) // it may open something
		return false
	case:
		if _, _, is_motion := _motion(e, v, t, act); !is_motion {
			_many_drop(v)
			return false
		}
	}

	extents := make([]Extent, len(carets), context.temp_allocator)
	for &caret, i in carets {
		_go_to(e, v, caret)
		start, end, kind := caret.at, caret.at, Kind.Exclusive
		line := line_of(t, caret.at)
		first, stop := layout.text_start(t.flow, line), line_end(t, line)
		#partial switch act {
		case .Whole_Lines, .Change_Line, .Yank_Line:
			start, end, kind = first, layout.text_start(t.flow, layout.lines_from(t.flow, line, _count(v) - 1)), .Linewise
		case .Delete, .Change, .Yank, .Delete_Character, .Substitute:
			if visual {
				start, end = min(caret.at, caret.anchor), after(t, max(caret.at, caret.anchor))
			} else {
				for _ in 0 ..< _count(v) do if end < stop do end = after(t, end)
			}
		case .Delete_Before:
			for _ in 0 ..< _count(v) do if start > first do start = glyph.prev(t.flow.text, start)
		case .Delete_Rest, .Change_Rest:
			end = stop
		case .Inside, .Around:
			if a, b, k, ok := object(t, e.current.path, caret.at, c, act == .Around); ok do start, end, kind = a, b, k
		case:
			m: Motion
			ok: bool
			#partial switch act {
			case .Find, .Find_Back, .Till, .Till_Back:
				m, ok = _find(t, caret.at, v.last_find, _count(v))
			case:
				m, ok, _ = _motion(e, v, t, act)
			}
			if operator == 0 {
				if !ok do continue
				caret.at = m.at
				caret.wanted_column, caret.column_known = m.wanted_column, m.keeps_column
				continue
			}
			if ok do start, end, kind = _reached(t, caret.at, m)
		}
		extents[i] = _extent(v, t, operator, start, end, kind, e.current.draft)
	}
	if operator == 0 {
		_set_carets(e, v, carets)
		v.count = 0
		return true
	}
	_go_to(e, v, carets[len(carets) - 1])
	_many_operate(e, v, t, operator, carets, extents)
	return true
}

// _many_operate runs operator on extents, one for each caret. The register
// gets them as lines, in the order of the text.
@(private)
_many_operate :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, operator: rune, carets: []Caret, extents: []Extent) {
	text := t.flow.text
	sorted := slice.clone(extents, context.temp_allocator)
	slice.sort_by(sorted, proc(a, b: Extent) -> bool {return a.start < b.start})
	if operator != 'y' && editor.refuses(e, sorted[0].start) {
		_reset(v)
		return
	}
	newline := rope.from_bytes(v.pool, {'\n'})
	defer rope.release(v.pool, newline)
	linewise := true
	for x in extents do linewise &&= x.linewise
	taken: ^rope.Node
	reached := 0
	for x, i in sorted {
		if i > 0 && x.end <= reached do continue // the same lines again
		if i > 0 && !linewise do _append_text(v, &taken, newline)
		piece := rope.slice(v.pool, text, max(x.start, reached), x.end)
		_append_text(v, &taken, piece)
		rope.release(v.pool, piece)
		reached = x.end
	}
	if rope.length(taken) > 0 do _keep(e, v, taken, linewise, copied = operator == 'y')
	else do rope.release(v.pool, taken)

	_set_mode(e, v, .Insert if operator == 'c' else .Normal)
	_reset(v)
	if operator == 'y' {
		for &caret, i in carets do if !extents[i].linewise do caret.at = extents[i].start
		_set_carets(e, v, carets)
		return
	}
	typings := make([]Typing, len(extents), context.temp_allocator)
	for x, i in extents do typings[i] = {start = x.cut, end = x.cut_end}
	_many_type(e, v, carets, typings)
	if operator != 'd' || !linewise do return
	now := text_of(e)
	left := _carets(e, v)
	for &caret in left do caret.at = first_nonblank(&now, line_of(&now, caret.at))
	_set_carets(e, v, left)
}

@(private)
_many_insert :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, carets: []Caret, act: Act) {
	topmost := max(int)
	for caret in carets do topmost = min(topmost, caret.at, caret.anchor if v.mode == .Visual else caret.at)
	if editor.refuses(e, topmost) {
		_reset(v)
		return
	}
	for &caret in carets {
		line := line_of(t, caret.at)
		stop := line_end(t, line)
		if v.mode == .Visual {
			first, last := min(caret.at, caret.anchor), max(caret.at, caret.anchor)
			caret.at = first if act == .Insert_At_Start else after(t, last)
			continue
		}
		#partial switch act {
		case .Append:
			if caret.at < stop do caret.at = after(t, caret.at)
		case .Insert_At_Start:
			caret.at = first_nonblank(t, line)
		case .Append_At_End:
			caret.at = stop
		}
	}
	_set_mode(e, v, .Insert)
	_reset(v)
	_set_carets(e, v, carets)
}

// _many_insert_key is a key of Insert mode at every cursor. Completion is for
// one: what fits differs from place to place.
@(private)
_many_insert_key :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, act: Act, key: keys.Key, bound: bool) {
	if bound {
		_one_only(e)
		return
	}
	_cancel_completion(e)
	carets := _carets(e, v)
	#partial switch act {
	case .None, .New_Line, .Indent, .Erase, .Erase_After, .Erase_Word, .Erase_Line:
		typings := make([]Typing, len(carets), context.temp_allocator)
		pair := v.pair
		for caret, i in carets {
			if !_is_replaying(v) do pair = _pair(e, t, caret.at, act, key)
			ok: bool
			if typings[i], ok = _typing(e, t, caret.at, act, key, pair); !ok do typings[i] = {start = caret.at, end = caret.at}
		}
		v.pair = pair
		_many_type(e, v, carets, typings)
	case:
		buffer.group_end(&e.current.buffer)
		buffer.group_begin(&e.current.buffer)
		for &caret in carets {
			_go_to(e, v, caret)
			m, ok, _ := _motion(e, v, t, act)
			if !ok do continue
			caret.at, caret.wanted_column, caret.column_known = m.at, m.wanted_column, m.keeps_column
		}
		_set_carets(e, v, carets)
	}
}

// _show_cursors shows the other cursors and what they select.
@(private)
_show_cursors :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text) {
	d := e.current
	if len(v.many.others) == 0 {
		_show(d, CURSORS_LAYER, nil)
		return
	}
	spans := make([dynamic]editor.Span, 0, 2 * len(v.many.others), context.temp_allocator)
	for caret in v.many.others {
		end := caret.at
		if end < line_end(t, line_of(t, end)) do end = after(t, end)
		if caret.anchor < caret.at do append(&spans, editor.Span{caret.anchor, caret.at, e.theme.selection})
		append(&spans, editor.Span{caret.at, end, e.theme.cursor})
		if caret.anchor > caret.at do append(&spans, editor.Span{end, after(t, caret.anchor), e.theme.selection})
	}
	slice.sort_by(spans[:], proc(a, b: editor.Span) -> bool {return a.start < b.start})
	_show(d, CURSORS_LAYER, spans[:])
}
