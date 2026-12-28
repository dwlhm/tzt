package markup

// Diagrams written in Mermaid, drawn with characters. What cannot be drawn
// truthfully stays code, and the box around it says why.

import "core:strings"
import "tzt:editor"

// DIAGRAMS is the language of the code that is drawn.
@(private)
DIAGRAMS :: "mermaid"

// Longer sources are not drawn: it is done again with every key typed in them.
@(private)
DIAGRAM_MAX :: 8 * 1024

@(private)
UNKNOWN_KIND :: "this kind is not drawn"
@(private)
TOO_LARGE :: "too large to draw"
@(private)
TOO_WIDE :: "too wide to draw"
@(private)
TOO_TALL :: "too tall to draw"
@(private)
TOO_TANGLED :: "its lines cross too much to draw"
@(private)
NOTHING :: "there is nothing to draw"

// Limits are what a drawing must fit in.
@(private)
Limits :: struct {
	rows, columns: int,
}

// _diagram shows the lines first to last, which include the fences, as a
// drawing, and returns "", or why it does not.
@(private)
_diagram :: proc(out: ^Out, text: string, lines: []Line, first, last: int, look: Look) -> (problem: string) {
	BEFORE :: "│ "
	if last <= first + 1 do return NOTHING
	source := text[lines[first + 1].start:lines[last - 1].end]
	if len(source) > DIAGRAM_MAX do return TOO_LARGE
	source, _ = strings.replace_all(source, "\t", " ", context.temp_allocator)

	limits := Limits {
		rows    = editor.figure_room(text[lines[first].start:lines[last].end]) - 2, // the box
		columns = look.width - editor.cells_of(look.indent) - editor.cells_of(BEFORE),
	}
	statements := _statements(source)
	if len(statements) == 0 do return NOTHING
	kind, _, rest := strings.partition(statements[0].text, " ")
	canvas: Canvas
	name: string
	switch kind {
	case "graph", "flowchart":
		name = "flowchart"
		canvas, problem = _flowchart(strings.trim_space(rest), statements[1:], look.theme, limits)
	case "sequenceDiagram":
		name = "sequence"
		canvas, problem = _sequence(statements[1:], look.theme, limits)
	case "xychart-beta", "xychart":
		name = "chart"
		canvas, problem = _plot(strings.trim_space(rest), statements[1:], look.theme, limits)
	case:
		return UNKNOWN_KIND
	}
	if problem != "" do return problem
	if canvas.columns > limits.columns do return TOO_WIDE
	if canvas.rows > limits.rows do return TOO_TALL

	theme := look.theme
	runs := make([dynamic]editor.Decor_Run, context.temp_allocator)
	edge := look.width - editor.cells_of(look.indent)
	join :: proc(parts: ..string) -> string {
		return strings.concatenate(parts, context.temp_allocator)
	}
	append(&runs, editor.Decor_Run{0, join(look.indent, "╭─ "), theme.rule}, editor.Decor_Run{0, name, theme.type_name})
	append(&runs, editor.Decor_Run{0, join(" ", _repeat("─", edge - 4 - len(name))), theme.rule})
	_runs(&canvas, &runs, 1, {0, join(look.indent, BEFORE), theme.rule})
	append(&runs, editor.Decor_Run{canvas.rows + 1, join(look.indent, "╰", _repeat("─", edge - 1)), theme.rule})
	append(&out.figures, editor.Decor_Figure{first, last, canvas.rows + 2, runs[:]})
	return ""
}

@(private)
_repeat :: proc(text: string, count: int) -> string {
	return strings.repeat(text, max(count, 0), context.temp_allocator)
}

// Statement is one of a source, and its line there, from 1.
@(private)
Statement :: struct {
	text: string,
	line: int,
}

// _statements takes source apart at line breaks, and at semicolons that are
// not quoted. Comments are left out.
@(private)
_statements :: proc(source: string) -> []Statement {
	found := make([dynamic]Statement, context.temp_allocator)
	add :: proc(found: ^[dynamic]Statement, part: string, line: int) {
		text := strings.trim_space(part)
		if text != "" do append(found, Statement{text, line})
	}
	rest := source
	number := 0
	for line in strings.split_lines_iterator(&rest) {
		number += 1
		if strings.has_prefix(strings.trim_space(line), "%%") do continue
		start := 0
		quoted := false
		for i in 0 ..< len(line) {
			if line[i] == '"' do quoted = !quoted
			if line[i] != ';' || quoted do continue
			add(&found, line[start:i], number)
			start = i + 1
		}
		add(&found, line[start:], number)
	}
	return found[:]
}

// _not_understood is the problem of a statement that makes no sense here.
@(private)
_not_understood :: proc(s: Statement) -> string {
	LONGEST :: 24
	text, more := s.text, ""
	if strings.rune_count(text) > LONGEST do text, more = strings.cut(text, 0, LONGEST), "…"
	return strings.concatenate({"not understood: ", text, more}, context.temp_allocator)
}

// _label_text returns what is written as it is shown: without quotes around it, and with
// line breaks where it asks for them.
@(private)
_label_text :: proc(written: string) -> string {
	text := strings.trim_space(written)
	if len(text) >= 2 && text[0] == '"' && text[len(text) - 1] == '"' do text = text[1:len(text) - 1]
	for tag in ([]string{"<br/>", "<br />", "<br>", "\\n"}) do text, _ = strings.replace_all(text, tag, "\n", context.temp_allocator)
	return strings.trim_space(text)
}

// _one_line returns text with its line breaks as blanks.
@(private)
_one_line :: proc(text: string) -> string {
	line, _ := strings.replace_all(_label_text(text), "\n", " ", context.temp_allocator)
	return line
}
