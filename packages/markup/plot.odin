package markup

// Charts of numbers: bars and lines over the same axes.

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import "tzt:editor"

@(private)
Series :: struct {
	name:   string,
	values: []f64,
	line:   bool, // else bars
}

@(private)
Plot :: struct {
	title, x_title, y_title: string,
	names:                   []string, // below the values
	x_range:                 [2]f64,
	x_ranged:                bool,
	range:                   [2]f64, // of the values
	ranged:                  bool,
	series:                  [dynamic]Series,
}

@(private)
POINTS_MAX :: 200
@(private)
SERIES_MAX :: 6
@(private)
PLOT_ROWS :: 10 // of the values
@(private)
PLOT_ROWS_MIN :: 4
@(private)
SLOT_MAX :: 10 // columns for one value

@(private)
_plot :: proc(direction: string, statements: []Statement, theme: editor.Theme, limits: Limits) -> (canvas: Canvas, problem: string) {
	if direction == "horizontal" do return {}, "horizontal charts are not drawn"
	p := Plot{series = make([dynamic]Series, context.temp_allocator)}
	for s in statements {
		word, _, rest := strings.partition(s.text, " ")
		rest = strings.trim_space(rest)
		ok := true
		switch word {
		case "title":
			p.title = _one_line(rest)
		case "x-axis":
			name, list, listed := _name_and_list(rest)
			p.x_title = name
			if listed do p.names = list
			else do p.x_title, p.x_range, p.x_ranged = _name_and_range(rest)
		case "y-axis":
			p.y_title, p.range, p.ranged = _name_and_range(rest)
		case "bar", "line":
			name, list, listed := _name_and_list(rest)
			values := make([]f64, len(list), context.temp_allocator)
			for text, i in list {
				number, good := strconv.parse_f64(text)
				ok &&= good && !math.is_nan(number) && !math.is_inf(number)
				values[i] = number
			}
			ok &&= listed && len(values) > 0
			append(&p.series, Series{name, values, word == "line"})
		case:
			ok = false
		}
		if !ok do return {}, _not_understood(s)
	}
	if len(p.series) == 0 do return {}, NOTHING
	return _draw_plot(&p, theme, limits)
}

// _name_and_list reads `"a name" [one, "two", 3]`, where the name may be left
// out.
@(private)
_name_and_list :: proc(text: string) -> (name: string, list: []string, ok: bool) {
	open := strings.index_byte(text, '[')
	if open < 0 || !strings.has_suffix(text, "]") do return
	found := make([dynamic]string, context.temp_allocator)
	rest := text[open + 1:len(text) - 1]
	start, quoted := 0, false
	for i in 0 ..= len(rest) {
		if i < len(rest) && rest[i] == '"' do quoted = !quoted
		if i < len(rest) && (rest[i] != ',' || quoted) do continue
		append(&found, _one_line(rest[start:i]))
		start = i + 1
	}
	return _one_line(text[:open]), found[:], !quoted
}

// _name_and_range reads `"a name" 0 --> 10`, where either may be left out.
@(private)
_name_and_range :: proc(text: string) -> (name: string, range: [2]f64, ok: bool) {
	before, arrow, after := strings.partition(text, "-->")
	if arrow == "" do return _one_line(text), {}, false
	before = strings.trim_space(before)
	cut := max(strings.last_index_byte(before, ' '), strings.last_index_byte(before, '"')) + 1
	lo, lo_ok := strconv.parse_f64(before[cut:])
	hi, hi_ok := strconv.parse_f64(strings.trim_space(after))
	if !lo_ok || !hi_ok || !(hi > lo) || math.is_inf(hi) || math.is_inf(lo) do return _one_line(text), {}, false
	return _one_line(before[:cut]), {lo, hi}, true
}

// _round_up returns the next number that people like to see on an axis.
@(private)
_round_up :: proc(value: f64) -> f64 {
	if value <= 0 do return 1
	power := math.pow(10, math.floor(math.log10(value)))
	for step in ([]f64{1, 1.2, 1.6, 2, 3, 4, 5, 6, 8}) do if step * power >= value do return step * power
	return 10 * power
}

@(private)
_number :: proc(value: f64) -> string {
	if abs(value) >= 1e15 do return fmt.tprintf("%.2e", value)
	text := fmt.tprintf("%.2f", value)
	return strings.trim_suffix(strings.trim_right(text, "0"), ".")
}

@(private)
_draw_plot :: proc(p: ^Plot, theme: editor.Theme, limits: Limits) -> (canvas: Canvas, problem: string) {
	points, bars := len(p.names), 0
	least, most := max(f64), min(f64)
	for series in p.series {
		points = max(points, len(series.values))
		if !series.line do bars += 1
		for value in series.values {
			least, most = min(least, value), max(most, value)
			if !series.line && value < 0 do return {}, "bars below zero are not drawn"
		}
	}
	if points > POINTS_MAX || len(p.series) > SERIES_MAX do return {}, TOO_LARGE
	lo, hi := p.range[0], p.range[1]
	if !p.ranged {
		lo = 0 if least >= 0 else -_round_up(-least)
		hi = _round_up(most)
		if least < 0 && most <= 0 do hi = 0
	}
	if !(hi > lo) || math.is_inf(hi - lo) do return {}, "its numbers have no range"

	names := make([]string, points, context.temp_allocator)
	for &name, i in names {
		if i < len(p.names) do name = p.names[i]
		else if p.x_ranged do name = _number(p.x_range[0] + (p.x_range[1] - p.x_range[0]) * f64(i) / f64(max(points - 1, 1)))
		else if len(p.names) == 0 do name = _number(f64(i + 1))
	}
	widest := 0
	for name in names do widest = max(widest, editor.cells_of(name))

	// Rows: title, values, axis, names, and what the axes and the colours mean.
	legend := len(p.series) > 1 || p.series[0].name != ""
	others := 2 + int(p.title != "") + int(p.x_title != "") + int(p.y_title != "") + int(legend)
	high := min(PLOT_ROWS, limits.rows - others)
	if high < PLOT_ROWS_MIN do return {}, TOO_TALL
	ticks := [3]string{_number(hi), _number((lo + hi) / 2), _number(lo)}
	left := 0
	for tick in ticks do left = max(left, editor.cells_of(tick))
	left += 2 // a blank and the axis
	slot := min((limits.columns - left) / points, max(SLOT_MAX, widest + 1))
	if slot < max(bars, 1) do return {}, TOO_WIDE
	// Names that do not fit side by side stand below every n-th value.
	every := 1
	if widest + 1 > slot {
		if len(p.names) > 0 do return {}, TOO_WIDE
		every = (widest + slot) / slot
	}

	wide := left + points * slot
	for text in ([]string{p.title, p.x_title, p.y_title}) do wide = max(wide, editor.cells_of(text))
	canvas = _canvas(high + others, wide, theme.faint)
	c := &canvas
	top := 0
	if p.title != "" {
		_write(c, 0, max((wide - editor.cells_of(p.title)) / 2, 0), p.title, theme.heading)
		top += 1
	}
	if p.y_title != "" {
		_write(c, top, 0, p.y_title, theme.comment)
		top += 1
	}
	bottom := top + high
	for tick, i in ticks {
		row := top + i * high / 2
		_write(c, row, left - 2 - editor.cells_of(tick), tick, theme.faint)
	}
	for row in top ..= bottom do _stroke(c, row, left - 1, {.Up, .Down} if row < bottom else {.Up, .Right}, .Normal, 1)
	for column in left ..< left + points * slot do _stroke(c, bottom, column, {.Left, .Right}, .Normal, 1)
	for name, i in names do if i % every == 0 {
		_write(c, bottom + 1, left + i * slot + max((slot - editor.cells_of(name)) / 2, 0), name, theme.faint)
	}
	row := bottom + 2
	if p.x_title != "" {
		_write(c, row, max(left + (points * slot - editor.cells_of(p.x_title)) / 2, 0), p.x_title, theme.comment)
		row += 1
	}

	colors := [SERIES_MAX]editor.Style{theme.function, theme.number, theme.sign_add, theme.theirs, theme.type_name, theme.warn}
	area := Area{c, top, left, high, points * slot, make([]editor.Style, high * points * slot, context.temp_allocator)}
	bar := 0
	for series, i in p.series do if !series.line {
		_draw_bars(&area, series, slot, bar, bars, lo, hi, colors[i])
		bar += 1
	}
	for series, i in p.series do if series.line do _draw_curve(&area, series, slot, lo, hi, colors[i])
	if legend {
		column := left
		for series, i in p.series {
			name := series.name
			if name == "" do name = fmt.tprintf("%s %d", "line" if series.line else "bar", i + 1)
			name = strings.concatenate({"━ " if series.line else "■ ", name}, context.temp_allocator)
			if column + editor.cells_of(name) > limits.columns do return {}, TOO_WIDE
			_write(c, row, column, name, colors[i])
			column += editor.cells_of(name) + 2
			c.columns = max(c.columns, wide)
		}
		if column > wide do _widen(c, column)
	}
	return
}

// _widen gives c more columns.
@(private)
_widen :: proc(c: ^Canvas, columns: int) {
	points := make([]Point, c.rows * columns, context.temp_allocator)
	for row in 0 ..< c.rows do copy(points[row * columns:], c.points[row * c.columns:][:c.columns])
	c.points, c.columns = points, columns
}

// Area is where the values are.
@(private)
Area :: struct {
	c:                     ^Canvas,
	top, left, high, wide: int,
	full:                  []editor.Style, // the bars that fill a cell
}

@(private)
_draw_bars :: proc(a: ^Area, series: Series, slot, index, count: int, lo, hi: f64, style: editor.Style) {
	EIGHTHS := [?]string{"▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"}
	thick := max((slot - 1) / count, 1)
	inset := (slot - thick * count) / 2
	for value, i in series.values {
		eighths := int(math.round(clamp((value - lo) / (hi - lo), 0, 1) * f64(a.high * len(EIGHTHS))))
		for depth in 0 ..< a.high {
			part := min(eighths - depth * len(EIGHTHS), len(EIGHTHS))
			if part <= 0 do break
			row := a.high - 1 - depth
			for x in 0 ..< thick {
				column := i * slot + inset + index * thick + x
				_write(a.c, a.top + row, a.left + column, EIGHTHS[part - 1], style)
				if part == len(EIGHTHS) do a.full[row * a.wide + column] = style
			}
		}
	}
}

// _draw_curve joins the values with a line of dots, eight in a cell.
@(private)
_draw_curve :: proc(a: ^Area, series: Series, slot: int, lo, hi: f64, style: editor.Style) {
	DOTS := [4][2]u8{{0x01, 0x08}, {0x02, 0x10}, {0x04, 0x20}, {0x40, 0x80}}
	cells := make([]u8, a.high * a.wide, context.temp_allocator)
	last: [2]int
	for value, i in series.values {
		share := clamp((value - lo) / (hi - lo), 0, 1)
		at := [2]int{i * slot * 2 + slot, int(math.round((1 - share) * f64(a.high * 4 - 1)))}
		if i == 0 do last = at
		steps := max(abs(at.x - last.x), abs(at.y - last.y), 1)
		for step in 0 ..= steps {
			x := last.x + (at.x - last.x) * step / steps
			y := last.y + (at.y - last.y) * step / steps
			cells[y / 4 * a.wide + x / 2] |= DOTS[y % 4][x % 2]
		}
		last = at
	}
	for bits, i in cells do if bits != 0 {
		row, column := i / a.wide, i % a.wide
		style := style
		style.bg = a.full[i].fg
		text := fmt.tprintf("%r", rune(0x2800 + int(bits)))
		drawn := false
		for &label in a.c.labels do if label.row == a.top + row && label.column == a.left + column {
			label.text, label.style, drawn = text, style, true
		}
		if !drawn do _write(a.c, a.top + row, a.left + column, text, style)
	}
}
