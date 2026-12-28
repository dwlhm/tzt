package markup

// Flowcharts: where everything goes. Nodes stand in layers, and every line goes
// from one layer to the next. One that has further to go passes through an
// empty item in each layer between, and a text on a line is an item of its own.
//
// "Along" is the way the chart goes, "across" the other: rows and columns, or
// columns and rows when it goes to the right.

import "core:slice"
import "core:strings"
import "tzt:editor"

@(private)
LABEL_MAX :: 24 // columns of a text before it breaks

@(private)
LINKS_MAX :: 200

@(private)
Item :: struct {
	node:       int, // -1: none
	label:      string, // of a line, for those that are no node
	lines:      []string, // of a node
	layer:      int,
	along:      int, // how much room it takes
	across:     int,
	center:     int, // across
	shift:      int, // of the line through it, for those that are no node
	order:      f64,
}

// Link is a line from an item to one in the next layer.
@(private)
Link :: struct {
	from, to:   int,
	start, end: Head,
	weight:     Weight,
	alone:      bool, // it shares no part with others
	exit, entry: int, // the lines it is part of where it starts and ends
	leaves, enters: int, // across, where it does
}

@(private)
Graph :: struct {
	items:  [dynamic]Item,
	links:  [dynamic]Link,
	layers: [][dynamic]int, // items in their order
	right:  bool,
}

@(private)
_layers :: proc(chart: Chart, right: bool, theme: editor.Theme, limits: Limits) -> (canvas: Canvas, problem: string) {
	g := _graph_of(chart, right)
	if len(g.links) > LINKS_MAX do return {}, TOO_LARGE
	_put_in_order(&g)
	if !_share(&g) do return {}, TOO_TANGLED
	_center(&g)
	return _draw_graph(&g, chart, theme, limits)
}

// _ranks returns the layer of every node, so that edges go forwards, and which
// edges had to be turned around for that.
@(private)
_ranks :: proc(chart: Chart) -> (ranks: []int, turned: []bool) {
	State :: enum u8 {
		New,
		Open,
		Done,
	}
	ranks = make([]int, len(chart.nodes), context.temp_allocator)
	turned = make([]bool, len(chart.edges), context.temp_allocator)
	states := make([]State, len(chart.nodes), context.temp_allocator)
	visit :: proc(chart: Chart, states: []State, turned: []bool, node: int) {
		states[node] = .Open
		for edge, i in chart.edges do if edge.from == node {
			switch states[edge.to] {
			case .New: visit(chart, states, turned, edge.to)
			case .Open: turned[i] = true
			case .Done:
			}
		}
		states[node] = .Done
	}
	for _, node in chart.nodes do if states[node] == .New do visit(chart, states, turned, node)
	ends :: proc(edge: Edge, turned: bool) -> (from, to: int) {
		return edge.to if turned else edge.from, edge.from if turned else edge.to
	}
	for _ in chart.nodes do for edge, i in chart.edges {
		from, to := ends(edge, turned[i])
		ranks[to] = max(ranks[to], ranks[from] + 1)
	}
	// What nothing leads to stands right before what it leads to.
	for _, node in chart.nodes {
		nearest := max(int)
		for edge, i in chart.edges {
			from, to := ends(edge, turned[i])
			if to == node do nearest = 0
			if from == node do nearest = min(nearest, ranks[to])
		}
		if nearest > 0 && nearest < max(int) do ranks[node] = nearest - 1
	}
	return
}

@(private)
_graph_of :: proc(chart: Chart, right: bool) -> (g: Graph) {
	ranks, turned := _ranks(chart)
	last := slice.max(ranks)
	labelled := make([]bool, last + 1, context.temp_allocator) // whether texts stand behind a rank
	for edge in chart.edges do if edge.label != "" do labelled[min(ranks[edge.from], ranks[edge.to])] = true
	layer_of := make([]int, last + 1, context.temp_allocator)
	for rank in 1 ..= last do layer_of[rank] = layer_of[rank - 1] + (2 if labelled[rank - 1] else 1)

	g.right = right
	g.items = make([dynamic]Item, context.temp_allocator)
	g.links = make([dynamic]Link, context.temp_allocator)
	g.layers = make([][dynamic]int, layer_of[last] + 1, context.temp_allocator)
	for &layer in g.layers do layer = make([dynamic]int, context.temp_allocator)
	place :: proc(g: ^Graph, item: Item) -> int {
		append(&g.items, item)
		append(&g.layers[item.layer], len(g.items) - 1)
		return len(g.items) - 1
	}
	for node, i in chart.nodes {
		label := strings.concatenate({node.label, " ↺"}, context.temp_allocator) if node.loops else node.label
		lines, wide := _wrapped(label, LABEL_MAX)
		wide += 4
		high := len(lines) + 2
		item := Item{node = i, lines = lines, layer = layer_of[ranks[i]], along = wide if right else high, across = high if right else wide}
		place(&g, item)
	}
	for edge, i in chart.edges {
		edge := edge
		if turned[i] {
			edge.from, edge.to = edge.to, edge.from
			edge.start, edge.end = edge.end, edge.start
		}
		label := edge.label
		before := edge.from
		for layer in g.items[edge.from].layer + 1 ..= g.items[edge.to].layer {
			link := Link{from = before, to = edge.to, weight = edge.weight, alone = turned[i] || edge.start != .None}
			if before == edge.from do link.start = edge.start
			if layer == g.items[edge.to].layer {
				link.end = edge.end
			} else {
				item := Item{node = -1, layer = layer, along = 1, across = 1}
				if label != "" {
					item.label = strings.concatenate({" ", label, " "}, context.temp_allocator)
					cells := editor.cells_of(item.label)
					if right do item.along = cells
					else do item.across = cells
					label = ""
				}
				link.to = place(&g, item)
			}
			append(&g.links, link)
			before = link.to
		}
	}
	return
}

// _put_in_order orders each layer so that few lines cross.
@(private)
_put_in_order :: proc(g: ^Graph) {
	ROUNDS :: 8
	number :: proc(g: ^Graph) {
		for layer in g.layers do for item, i in layer do g.items[item].order = f64(i)
	}
	crossings :: proc(g: ^Graph) -> (count: int) {
		for a, i in g.links do for b in g.links[i + 1:] {
			if g.items[a.from].layer != g.items[b.from].layer do continue
			from := g.items[a.from].order - g.items[b.from].order
			to := g.items[a.to].order - g.items[b.to].order
			if from * to < 0 do count += 1
		}
		return
	}
	number(g)
	fewest := crossings(g)
	best := make([][]int, len(g.layers), context.temp_allocator)
	for layer, i in g.layers do best[i] = slice.clone(layer[:], context.temp_allocator)
	for round in 0 ..< ROUNDS {
		if fewest == 0 do break
		down := round % 2 == 0
		for i in 0 ..< len(g.layers) {
			layer := g.layers[i if down else len(g.layers) - 1 - i][:]
			for item in layer do if middle, ok := _middle(g, item, down, proc(item: Item) -> f64 {return item.order}); ok {
				g.items[item].order = middle
			}
			context.user_ptr = g
			slice.stable_sort_by(layer, proc(a, b: int) -> bool {
				g := (^Graph)(context.user_ptr)
				return g.items[a].order < g.items[b].order
			})
			for item, place in layer do g.items[item].order = f64(place)
		}
		if count := crossings(g); count < fewest {
			fewest = count
			for layer, i in g.layers do copy(best[i], layer[:])
		}
	}
	for layer, i in best do copy(g.layers[i][:], layer)
	number(g)
}

// _middle returns the mean of what value says about the items that item has
// lines to, in the layer before it (up) or after it.
@(private)
_middle :: proc(g: ^Graph, item: int, up: bool, value: proc(item: Item) -> f64) -> (mean: f64, ok: bool) {
	count := 0
	for link in g.links {
		here, there := link.to if up else link.from, link.from if up else link.to
		if here != item do continue
		mean += value(g.items[there])
		count += 1
	}
	return mean / f64(max(count, 1)), count > 0
}

// _share decides which links are one line where they leave an item, and where
// they enter one, and makes nodes wide enough for all their lines. A line that
// goes to several items never joins another, or it would seem to come from
// there. false: they need more than one place at an item that has just one.
@(private)
_share :: proc(g: ^Graph) -> bool {
	for &link, i in g.links {
		link.exit = i
		for other, j in g.links[:i] {
			if other.from == link.from && !other.alone && !link.alone && other.weight == link.weight {
				link.exit = g.links[j].exit
				break
			}
		}
	}
	places := make([]int, len(g.links), context.temp_allocator) // how many each line goes to
	for link in g.links do places[link.exit] += 1
	for &link, i in g.links {
		link.entry = i
		if link.alone || places[link.exit] > 1 do continue
		for other, j in g.links[:i] {
			if other.to == link.to && !other.alone && other.weight == link.weight && other.end == link.end && places[other.exit] == 1 {
				link.entry = g.links[j].entry
				break
			}
		}
	}
	for &item, i in g.items {
		exits, entries := 0, 0
		for link, j in g.links {
			if link.from == i && link.exit == j do exits += 1
			if link.to == i && link.entry == j do entries += 1
		}
		places := max(exits, entries, 1)
		if g.right {
			if places > 1 do return false
			continue
		}
		if item.node >= 0 do item.across = max(item.across, PORT_STEP * 2 * (places - 1) + 5)
		item.across += 1 - item.across % 2 // so that its center is one
	}
	return true
}

// Columns between the lines at one side of a node.
@(private)
PORT_STEP :: 2

// _center gives every item its place across: near what it has lines to, in the
// order of its layer, and not on its neighbours.
@(private)
_center :: proc(g: ^Graph) {
	ROUNDS :: 6
	centers := make([]f64, len(g.items), context.temp_allocator)
	settle :: proc(g: ^Graph, layer: []int, wanted: []f64) {
		// The nearest places in order are means of what groups of neighbours
		// want; a group grows while it would overlap the one before it.
		Group :: struct {
			sum:   f64,
			count: int,
		}
		groups := make([dynamic]Group, context.temp_allocator)
		offsets := make([]int, len(layer), context.temp_allocator)
		for item, i in layer {
			if i > 0 do offsets[i] = offsets[i - 1] + _distance(g, layer[i - 1], item)
			append(&groups, Group{wanted[i] - f64(offsets[i]), 1})
			for n := len(groups); n > 1; n = len(groups) {
				a, b := groups[n - 2], groups[n - 1]
				if a.sum / f64(a.count) <= b.sum / f64(b.count) do break
				pop(&groups)
				groups[n - 2] = {a.sum + b.sum, a.count + b.count}
			}
		}
		i := 0
		for group in groups {
			start := int(group.sum / f64(group.count) + 1e6) - 1e6 // rounds down below 0, too
			if !g.right do start -= start %% PORT_STEP
			for _ in 0 ..< group.count {
				g.items[layer[i]].center = start + offsets[i]
				i += 1
			}
		}
	}
	for layer in g.layers {
		for _, i in layer do centers[i] = 0
		settle(g, layer[:], centers[:len(layer)])
	}
	for round in 0 ..< ROUNDS {
		up := round % 2 == 0
		for i in 0 ..< len(g.layers) {
			layer := g.layers[i if up else len(g.layers) - 1 - i]
			for item, j in layer {
				middle, ok := _middle(g, item, up, proc(item: Item) -> f64 {return f64(item.center)})
				centers[j] = middle if ok else f64(g.items[item].center)
			}
			settle(g, layer[:], centers[:len(layer)])
		}
	}
	// Neighbours that push each other also move those next to them, whose lines
	// could be straight. So let each go where it wants as far as there is room.
	// The last round is for lines on their way: they turn where they start.
	for round in 0 ..= ROUNDS {
		up := round % 2 != 0
		for i in 0 ..< len(g.layers) {
			layer := g.layers[i if up else len(g.layers) - 1 - i]
			for item, j in layer {
				if round == ROUNDS && g.items[item].node >= 0 do continue
				middle := _middle(g, item, up, proc(item: Item) -> f64 {return f64(item.center)}) or_continue
				wanted := int(middle)
				if !g.right do wanted -= wanted %% PORT_STEP
				if j > 0 do wanted = max(wanted, g.items[layer[j - 1]].center + _distance(g, layer[j - 1], item))
				if j < len(layer) - 1 do wanted = min(wanted, g.items[layer[j + 1]].center - _distance(g, item, layer[j + 1]))
				g.items[item].center = wanted
			}
		}
	}
	least := max(int)
	for item in g.items do least = min(least, item.center - item.across / 2)
	if !g.right do least -= least %% PORT_STEP
	for &item in g.items do item.center -= least
}

// _distance returns how far apart the centers of two neighbours are.
@(private)
_distance :: proc(g: ^Graph, a, b: int) -> int {
	a, b := g.items[a], g.items[b]
	between := 0 if g.right else 2
	if a.node >= 0 && b.node >= 0 do between = 1 if g.right else 3
	distance := a.across - a.across / 2 + b.across / 2 + between
	if !g.right do distance += distance % PORT_STEP
	return distance
}

// _spread sets where across the lines at one side of each item are. The one
// that has the straightest way is in the middle.
@(private)
_spread :: proc(g: ^Graph, leaving: bool, layer: int) {
	Line_End :: struct {
		line: int,
		far:  f64, // the mean of where it goes
	}
	for index in g.layers[layer] {
		ends := make([dynamic]Line_End, context.temp_allocator)
		for link, i in g.links {
			if (link.from if leaving else link.to) != index || (link.exit if leaving else link.entry) != i do continue
			sum, count := 0, 0
			for other in g.links do if (other.exit if leaving else other.entry) == i {
				sum += g.items[other.to if leaving else other.from].center
				count += 1
			}
			append(&ends, Line_End{i, f64(sum) / f64(count)})
		}
		slice.stable_sort_by(ends[:], proc(a, b: Line_End) -> bool {return a.far < b.far})
		item := g.items[index]
		nearest := 0
		for end, i in ends do if abs(end.far - f64(item.center)) < abs(ends[nearest].far - f64(item.center)) do nearest = i
		for end, place in ends do for &link in g.links {
			if (link.exit if leaving else link.entry) != end.line do continue
			at := item.center + (place - nearest) * PORT_STEP + item.shift
			if leaving do link.leaves = at
			else do link.enters = at
		}
	}
}

// Net is a line that leaves an item, with all the places it goes to.
@(private)
Net :: struct {
	exit:   int,
	at:     int, // across, where it leaves
	lo, hi: int, // across, all of it
	track:  int, // along, counted from 0; -1: it is straight
}

// _tracks gives every line between a layer and the next one the row on which it
// goes across, so that no two are on top of each other. false: that cannot be.
@(private)
_tracks :: proc(g: ^Graph, layer: int) -> (nets: [dynamic]Net, count: int, ok: bool) {
	nets = make([dynamic]Net, context.temp_allocator)
	for link, i in g.links do if g.items[link.from].layer == layer {
		if link.exit == i do append(&nets, Net{i, link.leaves, link.leaves, link.leaves, -1})
		for &net in nets do if net.exit == link.exit {
			net.lo, net.hi = min(net.lo, link.enters), max(net.hi, link.enters)
		}
	}
	enters :: proc(g: ^Graph, net: Net, at: int) -> bool {
		for link in g.links do if link.exit == net.exit && link.enters == at do return true
		return false
	}
	left := 0
	for net in nets do if net.lo < net.hi do left += 1
	for left > 0 {
		placed := false
		for &net, i in nets {
			if net.track >= 0 || net.lo == net.hi do continue
			// Where another line leaves above the end of this one, that one must
			// turn away first.
			first := 0
			waits := false
			for other, j in nets do if i != j && other.lo < other.hi && enters(g, net, other.at) {
				if other.track < 0 do waits = true
				first = max(first, other.track + 1)
			}
			if waits do continue
			for free := false; !free; {
				free = true
				for other in nets do if other.track == first && other.lo <= net.hi && other.hi >= net.lo {
					free = false
					first += 1
					break
				}
			}
			net.track = first
			count = max(count, first + 1)
			left -= 1
			placed = true
		}
		if !placed do return nets, 0, false
	}
	return nets, count, true
}

@(private)
_draw_graph :: proc(g: ^Graph, chart: Chart, theme: editor.Theme, limits: Limits) -> (canvas: Canvas, problem: string) {
	starts := make([]int, len(g.layers), context.temp_allocator)
	depths := make([]int, len(g.layers), context.temp_allocator)
	nets := make([][dynamic]Net, len(g.layers), context.temp_allocator)
	leads := make([]int, len(g.layers), context.temp_allocator) // before the first track
	along, across := 0, 0
	for layer, i in g.layers {
		starts[i] = along
		for item in layer do depths[i] = max(depths[i], g.items[item].along)
		along += depths[i]
		if i == len(g.layers) - 1 do break

		_spread(g, true, i)
		_spread(g, false, i + 1)
		tracks: int
		ok: bool
		nets[i], tracks, ok = _tracks(g, i)
		if !ok {
			if g.right do return {}, TOO_TANGLED
			// Lines leave at even columns, so none is above one that enters at
			// an odd one.
			for item in g.layers[i + 1] do g.items[item].shift = 1
			_spread(g, false, i + 1)
			nets[i], tracks, ok = _tracks(g, i)
			if !ok do return {}, TOO_TANGLED
			for item in g.layers[i + 1] do if g.items[item].node >= 0 do g.items[item].shift = 0
		}
		text_only := true // the next layer has no nodes, so no line ends there
		for item in g.layers[i + 1] do if g.items[item].node >= 0 do text_only = false
		for link in g.links do if g.items[link.from].layer == i && link.start != .None do leads[i] = 1
		if g.right do leads[i] = max(leads[i], 1)
		gap := leads[i] + tracks + (2 if g.right && !text_only else 1)
		if tracks == 0 && !text_only do gap = max(gap, 3 if g.right else 2)
		along += gap
	}
	for item in g.items do across = max(across, item.center + item.shift - item.across / 2 + item.across)
	rows, columns := (across if g.right else along), (along if g.right else across)
	if columns > limits.columns do return {}, TOO_WIDE
	if rows > limits.rows do return {}, TOO_TALL

	canvas = _canvas(rows, columns, theme.faint)
	c := &canvas
	// The two ways, as sides: back and on along, less and more across.
	stroke :: proc(c: ^Canvas, right: bool, along, across: int, back, on, less, more: bool, weight: Weight, owner: int) {
		sides: Sides
		if back do sides += {.Left if right else .Up}
		if on do sides += {.Right if right else .Down}
		if less do sides += {.Up if right else .Left}
		if more do sides += {.Down if right else .Right}
		_stroke(c, across if right else along, along if right else across, sides, weight, owner)
	}
	for link in g.links {
		layer := g.items[link.from].layer
		turn := -1
		for net in nets[layer] do if net.exit == link.exit && net.track >= 0 {
			turn = starts[layer] + depths[layer] + leads[layer] + net.track
		}
		first := starts[layer] + g.items[link.from].along
		last := starts[layer + 1] - 1
		straight := link.leaves == link.enters
		owner := link.exit + 1
		for at in first ..= last {
			switch {
			case straight || at < turn: stroke(c, g.right, at, link.leaves, true, true, false, false, link.weight, owner)
			case at > turn: stroke(c, g.right, at, link.enters, true, true, false, false, link.weight, owner)
			case:
				lo, hi := min(link.leaves, link.enters), max(link.leaves, link.enters)
				for x in lo ..= hi {
					stroke(c, g.right, at, x, x == link.leaves, x == link.enters, x > lo, x < hi, link.weight, owner)
				}
			}
		}
		_draw_head(c, g.right, first, link.leaves, link.start, false, theme)
		_draw_head(c, g.right, last, link.enters, link.end, true, theme)
	}
	for item, i in g.items {
		row, column := starts[item.layer], item.center - item.across / 2
		if g.right do row, column = column, row
		if item.node >= 0 {
			_draw_node(c, chart.nodes[item.node], item, row, column, item.along if g.right else item.across, theme)
			continue
		}
		at := item.center + item.shift
		for depth in 0 ..< depths[item.layer] {
			// The line that enters is the one that leaves.
			stroke(c, g.right, starts[item.layer] + depth, at, true, true, false, false, _weight_of(g, i), -1 - i)
		}
		if item.label != "" do _write(c, row, column, item.label, theme.comment)
	}
	return
}

@(private)
_weight_of :: proc(g: ^Graph, item: int) -> Weight {
	for link in g.links do if link.from == item do return link.weight
	return .Normal
}

@(private)
_draw_head :: proc(c: ^Canvas, right: bool, along, across: int, head: Head, on: bool, theme: editor.Theme) {
	sign: string
	switch head {
	case .None: return
	case .Arrow: sign = ("▶" if on else "◀") if right else ("▼" if on else "▲")
	case .Circle: sign = "○"
	case .Cross: sign = "×"
	}
	_write(c, across if right else along, along if right else across, sign, theme.theirs)
}

@(private)
_draw_node :: proc(c: ^Canvas, node: Node, item: Item, row, column, wide: int, theme: editor.Theme) {
	corners: [4]string
	style: editor.Style
	switch node.shape {
	case .Box: corners, style = {"┌", "┐", "└", "┘"}, theme.function
	case .Round: corners, style = {"╭", "╮", "╰", "╯"}, theme.sign_add
	case .Choice: corners, style = {"╱", "╲", "╲", "╱"}, theme.warn
	case .Store: corners, style = {"╒", "╕", "╘", "╛"}, theme.type_name
	}
	edge := _repeat("═" if node.shape == .Store else "─", wide - 2)
	_write(c, row, column, strings.concatenate({corners[0], edge, corners[1]}, context.temp_allocator), style)
	for line, i in item.lines {
		free := wide - 2 - editor.cells_of(line)
		_write(c, row + 1 + i, column, strings.concatenate({"│", _repeat(" ", free / 2)}, context.temp_allocator), style)
		text := strings.concatenate({line, _repeat(" ", free - free / 2)}, context.temp_allocator)
		_write(c, row + 1 + i, column + 1 + free / 2, text, theme.strong)
		_write(c, row + 1 + i, column + wide - 1, "│", style)
	}
	_write(c, row + 1 + len(item.lines), column, strings.concatenate({corners[2], edge, corners[3]}, context.temp_allocator), style)
}
