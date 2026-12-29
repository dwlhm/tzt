package vim

// Motions as keys ask for them, and operators on what they reach.

import "core:fmt"
import "core:strings"
import "tzt:editor"
import "tzt:glyph"
import "tzt:layout"
import "tzt:rope"

// Extent is what an operator takes: the bytes [start, end) for the register,
// and those it removes, [cut, cut_end).
@(private)
Extent :: struct {
	first, last:  int, // lines
	start, end:   int,
	cut, cut_end: int,
	linewise:     bool,
}

// _count multiplies the counts before and after the operator.
@(private)
_count :: proc(v: ^Vim) -> int {
	return min(max(v.count, 1) * max(v.op_count, 1), 1_000_000)
}

// _whole_lines is the second key of dd, cc and so on.
@(private)
_whole_lines :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text) {
	line := line_of(t, e.current.view.cursor)
	last := layout.lines_from(t.flow, line, _count(v) - 1)
	_operate(e, v, t, layout.text_start(t.flow, line), layout.text_start(t.flow, last), .Linewise)
}

// _motion works on the lines that are shown. For an operator only j, k and
// Enter do: what the others reach is counted in the text, so that a word or a
// character deleted next to hidden lines never takes those along.
@(private)
_motion :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, act: Act) -> (m: Motion, ok, is_motion: bool) {
	shown, whole := t, t^
	whole.flow.hidden = nil
	t := &whole if v.operator != 0 else t
	cursor := e.current.view.cursor
	line := line_of(t, cursor)
	count := _count(v)
	is_motion = true
	repeat :: proc(t: ^Text, from, count: int, big: bool, step: proc(t: ^Text, from: int, big: bool) -> (int, bool)) -> (at: int, ok: bool) {
		at = from
		for _ in 0 ..< count {
			next := step(t, at, big) or_break
			if next == at do break
			at, ok = next, true
		}
		return
	}
	#partial switch act {
	case .Left:
		m.at = cursor
		first := layout.text_start(t.flow, line)
		for _ in 0 ..< count do if m.at > first do m.at = glyph.prev(t.flow.text, m.at)
		ok = m.at < cursor
	case .Right:
		m.at = cursor
		end := line_end(t, line)
		for _ in 0 ..< count do if m.at < end do m.at = after(t, m.at)
		ok = m.at > cursor
	case .Down:
		m, ok = lines(e, shown, count)
	case .Up:
		m, ok = lines(e, shown, -count)
	case .Line_Start:
		m.at, ok = layout.text_start(t.flow, line), true
	case .First_Nonblank:
		m.at, ok = first_nonblank(t, line), true
	case .Line_End:
		target := layout.lines_from(t.flow, line, count - 1)
		m = {at = line_end(t, target), kind = .Exclusive, keeps_column = true, wanted_column = END_COLUMN}
		ok = true
	case .First_Line, .Last_Line:
		target := layout.first_shown(t.flow) if act == .First_Line else layout.last_shown(t.flow)
		if v.count > 0 || v.op_count > 0 do target = min(count - 1, layout.last_line(t.flow.text))
		m, ok = to_line(e, t, target), true
		m.jump = true
	case .Function, .Function_Back:
		m, ok = scope_jump(t, e.current.path, cursor, .Function, act == .Function, count), true
	case .Type, .Type_Back:
		m, ok = scope_jump(t, e.current.path, cursor, .Type_Decl, act == .Type, count), true
	case .Word, .Big_Word:
		big := act == .Big_Word
		if v.operator == 'c' && class_at(t, cursor, false) != .Blank && class_at(t, cursor, false) != .Newline {
			// cw changes the word and leaves the space after it.
			m.kind = .Inclusive
			m.at, ok = word_end(t, cursor, big, here = true)
			for _ in 1 ..< count do m.at = word_end(t, m.at, big, here = false) or_break
			break
		}
		m.at, ok = repeat(t, cursor, count, big, word_forward)
		if v.operator != 0 && ok {
			// The last word of a line does not take the line break along.
			if to := line_of(t, m.at); to > line && m.at <= first_nonblank(t, to) do m.at = max(line_end(t, to - 1), cursor)
			m.at = min(m.at, line_end(t, line_of(t, m.at)))
		}
	case .Word_End, .Big_Word_End:
		m.kind = .Inclusive
		m.at, ok = repeat(t, cursor, count, act == .Big_Word_End, proc(t: ^Text, from: int, big: bool) -> (int, bool) {
			return word_end(t, from, big, here = false)
		})
	case .Word_Back, .Big_Word_Back:
		m.at, ok = repeat(t, cursor, count, act == .Big_Word_Back, word_back)
	case .Paragraph_Back:
		m.at, ok = repeat(t, cursor, count, false, proc(t: ^Text, from: int, _: bool) -> (int, bool) {return paragraph(t, from, -1)})
	case .Paragraph:
		m.at, ok = repeat(t, cursor, count, false, proc(t: ^Text, from: int, _: bool) -> (int, bool) {return paragraph(t, from, 1)})
	case .Match:
		m.kind = .Inclusive
		m.at, ok = matching(t, cursor)
	case .Find_Again, .Find_Again_Back:
		f := v.last_find
		if act == .Find_Again_Back do f.backward = !f.backward
		m, ok = _find(t, cursor, f, count)
	case .Next_Line:
		if v.operator == 0 {
			prev_doc, prev_cursor := e.current, cursor
			if editor.follow(e) {
				_record_jump(v, prev_doc, prev_cursor)
				_reset(v)
				return m, true, true
			}
		}
		m, ok = lines(e, shown, count)
		if ok do m = {at = first_nonblank(t, line_of(t, m.at)), kind = .Linewise}
	case:
		return {}, false, false
	}
	return
}

@(private)
_find :: proc(t: ^Text, cursor: int, f: Find, count: int) -> (m: Motion, ok: bool) {
	if f.char == 0 do return
	m.kind = .Exclusive if f.backward else .Inclusive
	m.at, ok = find_char(t, cursor, f, count)
	return
}

// _move ends a motion: it moves the cursor or gives the operator its range.
@(private)
_move :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, m: Motion, ok: bool) {
	d := e.current
	if d.text != t.flow.text || e.hold.active do return // the key opened something else
	if !ok {
		_reset(v)
		return
	}
	if v.operator == 0 {
		if m.jump && m.at != d.view.cursor do _record_jump(v, d, d.view.cursor)
		editor.move(d, m.at)
		if m.keeps_column do d.view.wanted_column, d.view.column_known = m.wanted_column, true
		v.count = 0
		return
	}
	start, end, kind := _reached(t, d.view.cursor, m)
	_operate(e, v, t, start, end, kind)
}

// _reached returns what lies between from and the end of the motion m.
@(private)
_reached :: proc(t: ^Text, from: int, m: Motion) -> (start, end: int, kind: Kind) {
	start, end = min(from, m.at), max(from, m.at)
	kind = .Linewise if m.kind == .Linewise else .Exclusive
	if m.kind == .Inclusive do end = after(t, end)
	// Vim: an exclusive motion that ends at the start of a line stops at the
	// end of the line before, and takes whole lines when it began at a start.
	if first, last := line_of(t, start), line_of(t, end); m.kind == .Exclusive && last > first && end == layout.text_start(t.flow, last) {
		end = line_end(t, last - 1)
		if start <= first_nonblank(t, first) do kind = .Linewise
	}
	return
}

// _extent works out what operator takes of [start, end). Linewise takes every
// line that start and end lie on. draft is that of the document.
@(private)
_extent :: proc(v: ^Vim, t: ^Text, operator: rune, start, end: int, kind: Kind, draft: int) -> (x: Extent) {
	text := t.flow.text
	x = {line_of(t, start), line_of(t, end), start, end, start, end, kind == .Linewise}
	// Vim: d over several lines takes them whole when nothing else is on them.
	if operator == 'd' && v.mode == .Normal && x.first < x.last && start <= first_nonblank(t, x.first) {
		rest := end
		for rest < line_end(t, x.last) && class_at(t, rest, false) == .Blank do rest = after(t, rest)
		if rest == line_end(t, x.last) do x.linewise = true
	}
	if !x.linewise do return
	x.start, x.end = rope.line_start(text, x.first), rope.line_start(text, x.last + 1)
	x.cut, x.cut_end = x.start, x.end
	switch operator {
	case 'd':
		// The last line has no break of its own: take the one before it, unless
		// that is of the Readout above.
		if x.end == rope.length(text) && x.start > draft && rope.line_end(text, x.last) == x.end do x.cut -= 1
	case 'c':
		x.cut = first_nonblank(t, x.first)
		x.cut_end = max(line_end(t, x.last), x.cut)
	}
	return
}

// _operate runs the operator on [start, end).
@(private)
_operate :: proc(e: ^editor.Editor, v: ^Vim, t: ^Text, start, end: int, kind: Kind) {
	operator := v.operator
	end := end
	if kind == .Linewise {
		// A closed fold is taken whole.
		last := line_of(t, end)
		if folded := _fold_end(e, t, last); folded > last do end = layout.text_start(t.flow, folded)
	}
	d := e.current
	x := _extent(v, t, operator, start, end, kind, d.draft)
	if operator != 'y' && editor.refuses(e, x.start) {
		_reset(v)
		return
	}
	if operator == SURROUND {
		_surround_range(e, v, t, start, end, kind)
		return
	}
	text := t.flow.text
	defer {
		_reset(v)
		if operator != 'c' do _set_mode(e, v, .Normal)
	}
	switch operator {
	case '!':
		_start_filter(e, v, text, x.first, x.last)
	case '>', '<':
		_shift(e, t, x.first, x.last, operator == '>')
	case 'y':
		_yank(e, v, text, x.start, x.end, x.linewise, copied = true)
		if !x.linewise {
			editor.move(d, start)
		} else if start < d.view.cursor {
			editor.move(d, layout.at_column(t.flow, x.first, layout.column(t.flow, d.view.cursor)))
		}
	case 'd':
		_yank(e, v, text, x.start, x.end, x.linewise)
		column := layout.column(t.flow, d.view.cursor) if x.linewise else 0
		editor.change(e, x.cut, x.cut_end, nil, x.cut)
		if !x.linewise do return
		now := text_of(e)
		editor.move(d, layout.at_column(now.flow, next_shown(&now, min(x.first, layout.last_line(d.text))), column))
	case 'c':
		_yank(e, v, text, x.start, x.end, x.linewise)
		_set_mode(e, v, .Insert)
		editor.change(e, x.cut, x.cut_end, nil, x.cut)
	}
}

@(private)
_start_filter :: proc(e: ^editor.Editor, v: ^Vim, text: ^rope.Node, first, last: int) {
	v.filtered = _range_of(e.current, rope.line_start(text, first), rope.line_start(text, last + 1))
	editor.ask(e, "!", v, _submit_filter)
}

@(private)
_submit_filter :: proc(e: ^editor.Editor, data: rawptr, text: string) {
	v := (^Vim)(data)
	cmd := strings.trim_space(text)
	if cmd == "" do return
	// The prompt does not show which lines it is about, and a program may do
	// anything: not even when they only moved does it run on its own account.
	start, end, ok := _range_now(e, v.filtered, still = true)
	if !ok do return
	buf: [64]u8
	prefix := fmt.bprintf(buf[:], "%d %d ", start, end)
	editor.run(e, "shell-filter", strings.concatenate({prefix, cmd}, context.temp_allocator))
}
