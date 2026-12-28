package markup

// Flowcharts: reading them. How they are laid out is in layers.odin.

import "core:strings"
import "tzt:editor"

@(private)
Shape :: enum {
	Box,
	Round,
	Choice,
	Store,
}

@(private)
Head :: enum {
	None,
	Arrow,
	Circle,
	Cross,
}

@(private)
Node :: struct {
	id, label: string,
	shape:     Shape,
	loops:     bool, // it has a line to itself
}

@(private)
Edge :: struct {
	from, to:   int,
	start, end: Head,
	weight:     Weight,
	label:      string,
}

@(private)
Chart :: struct {
	nodes: [dynamic]Node,
	edges: [dynamic]Edge,
}

@(private)
NODES_MAX :: 60
@(private)
EDGES_MAX :: 120

@(private)
_flowchart :: proc(direction: string, statements: []Statement, theme: editor.Theme, limits: Limits) -> (canvas: Canvas, problem: string) {
	chart := Chart{make([dynamic]Node, context.temp_allocator), make([dynamic]Edge, context.temp_allocator)}
	across, backwards := false, false
	switch direction {
	case "", "TD", "TB":
	case "BT": backwards = true
	case "LR": across = true
	case "RL": across, backwards = true, true
	case: return {}, "not understood: a direction like this"
	}
	for s in statements {
		word, _, _ := strings.partition(s.text, " ")
		switch word {
		case "classDef", "class", "style", "linkStyle", "click":
			continue // looks, which are those of the editor here
		case "subgraph":
			return {}, "groups (subgraph) are not drawn"
		}
		if !_read_edges(&chart, s.text) do return {}, _not_understood(s)
	}
	if len(chart.nodes) == 0 do return {}, NOTHING
	if len(chart.nodes) > NODES_MAX || len(chart.edges) > EDGES_MAX do return {}, TOO_LARGE
	if backwards do for &edge in chart.edges {
		edge.from, edge.to = edge.to, edge.from
		edge.start, edge.end = edge.end, edge.start
	}
	// The direction is a wish: what does not fit goes the other way.
	canvas, problem = _layers(chart, across, theme, limits)
	if problem != "" {
		if other, still := _layers(chart, !across, theme, limits); still == "" do return other, ""
	}
	return
}

// _read_edges reads "A --> B & C -- text --> D".
@(private)
_read_edges :: proc(chart: ^Chart, text: string) -> bool {
	at := 0
	before := _read_nodes(chart, text, &at) or_return
	for {
		_skip_blanks(text, &at)
		if at >= len(text) do return true
		edge := _read_line(text, &at) or_return
		after := _read_nodes(chart, text, &at) or_return
		for from in before do for to in after {
			if from == to {
				chart.nodes[from].loops = true
				continue
			}
			edge.from, edge.to = from, to
			append(&chart.edges, edge)
		}
		before = after
	}
}

@(private)
_skip_blanks :: proc(text: string, at: ^int) {
	for at^ < len(text) && text[at^] == ' ' do at^ += 1
}

@(private)
_read_nodes :: proc(chart: ^Chart, text: string, at: ^int) -> (nodes: []int, ok: bool) {
	found := make([dynamic]int, context.temp_allocator)
	for {
		append(&found, _read_node(chart, text, at) or_return)
		_skip_blanks(text, at)
		if at^ >= len(text) || text[at^] != '&' do return found[:], true
		at^ += 1
	}
}

@(private)
BRACKETS := []struct {
	open, close: string,
	shape:       Shape,
} {
	{"(((", ")))", .Round},
	{"([", "])", .Round},
	{"((", "))", .Round},
	{"[(", ")]", .Store},
	{"[[", "]]", .Box},
	{"[/", "/]", .Box},
	{"[/", "\\]", .Box},
	{"[\\", "\\]", .Box},
	{"[\\", "/]", .Box},
	{"{{", "}}", .Choice},
	{"[", "]", .Box},
	{"(", ")", .Round},
	{"{", "}", .Choice},
	{">", "]", .Box},
}

@(private)
_read_node :: proc(chart: ^Chart, text: string, at: ^int) -> (index: int, ok: bool) {
	_skip_blanks(text, at)
	start := at^
	is_name :: proc(c: u8) -> bool {
		switch c {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_', 0x80 ..= 0xff: return true
		}
		return false
	}
	for at^ < len(text) {
		c := text[at^]
		joins := (c == '-' || c == '.') && at^ > start && is_name(text[at^ - 1]) && at^ + 1 < len(text) && is_name(text[at^ + 1])
		if !is_name(c) && !joins do break
		at^ += 1
	}
	if at^ == start do return
	id := text[start:at^]
	index = -1
	for node, i in chart.nodes do if node.id == id do index = i
	if index < 0 {
		index = len(chart.nodes)
		append(&chart.nodes, Node{id = id, label = id})
	}
	for bracket in BRACKETS do if strings.has_prefix(text[at^:], bracket.open) {
		from := at^ + len(bracket.open)
		size := 0
		if from < len(text) && text[from] == '"' { // what is quoted may have brackets
			quoted := strings.index_byte(text[from + 1:], '"')
			if quoted < 0 do return
			size = quoted + 2
		}
		close := strings.index(text[from + size:], bracket.close)
		if close < 0 do continue
		size += close
		node := &chart.nodes[index]
		node.label, node.shape = _label_text(text[from:from + size]), bracket.shape
		if node.label == "" do node.label = id
		at^ = from + size + len(bracket.close)
		break
	}
	if strings.has_prefix(text[at^:], ":::") {
		at^ += 3
		for at^ < len(text) && (is_name(text[at^]) || text[at^] == '-') do at^ += 1
	}
	return index, true
}

// _read_line reads what is between two nodes: "-->", "-.->", "==>", with a text
// inside of it or, between pipes, after it.
@(private)
_read_line :: proc(text: string, at: ^int) -> (edge: Edge, ok: bool) {
	head_of :: proc(c: u8) -> Head {
		switch c {
		case '<', '>': return .Arrow
		case 'o': return .Circle
		case 'x': return .Cross
		}
		return .None
	}
	i := at^
	if i + 1 < len(text) && text[i] != '>' && head_of(text[i]) != .None {
		edge.start = head_of(text[i])
		i += 1
	}
	if i + 1 >= len(text) do return
	mark := text[i]
	CLOSES := [Weight]string{.Normal = "--", .Dotted = ".-", .Thick = "=="}
	switch {
	case mark == '-' && text[i + 1] == '.': edge.weight = .Dotted
	case mark == '-' && text[i + 1] == '-': edge.weight = .Normal
	case mark == '=' && text[i + 1] == '=': edge.weight = .Thick
	case: return
	}
	// stroke reads the rest of a line of this weight and the head at its end.
	stroke :: proc(text: string, at: int, weight: Weight) -> (end: int, head: Head, whole: bool) {
		end = at
		if weight == .Dotted {
			if end < len(text) && text[end] == '-' do end += 1
			for end < len(text) && text[end] == '.' do end += 1
			if end >= len(text) || text[end] != '-' do return end, .None, false
			end += 1
			whole = true
		} else {
			for end < len(text) && text[end] == ('-' if weight == .Normal else '=') do end += 1
			whole = end - at >= 3
		}
		if end < len(text) && text[end] != '<' && head_of(text[end]) != .None {
			return end + 1, head_of(text[end]), true
		}
		return
	}
	end, head, whole := stroke(text, i, edge.weight)
	if !whole { // a text follows, and then the rest of the line
		close := strings.index(text[end:], CLOSES[edge.weight])
		if close < 0 do return
		edge.label = _one_line(text[end:end + close])
		end, head, _ = stroke(text, end + close, edge.weight)
	}
	edge.end = head
	_skip_blanks(text, &end)
	if end < len(text) && text[end] == '|' {
		close := strings.index_byte(text[end + 1:], '|')
		if close < 0 do return
		edge.label = _one_line(text[end + 1:end + 1 + close])
		end += close + 2
	}
	at^ = end
	return edge, true
}
