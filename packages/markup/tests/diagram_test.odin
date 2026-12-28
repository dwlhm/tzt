package markup_tests

import "core:fmt"
import "core:math/rand"
import "core:strings"
import "core:testing"
import "core:time"
import "core:unicode/utf8"
import "tzt:editor"
import "tzt:markup"
import "tzt:testkit"

// drawn shows source as a diagram and returns the rows of its box. Lines of
// comments give it as many rows as it needs.
@(private = "file")
drawn :: proc(source: string, rows := 60, columns := 60, room := 0) -> string {
	s: Stage
	comments := strings.repeat("%% ..........\n", room, context.temp_allocator)
	show(&s, fmt.tprintf("```mermaid\n%s\n%s```", source, comments), columns, rows = rows)
	defer stop(&s)
	return shown(&s)
}

@(private = "file")
expect_drawn :: proc(t: ^testing.T, source, want: string, columns := 60, loc := #caller_location) {
	got := drawn(source, columns = columns)
	lines := strings.split_lines(got, context.temp_allocator)
	b := strings.builder_make(context.temp_allocator)
	for line in lines[1:max(len(lines) - 1, 1)] do fmt.sbprintf(&b, "%s\n", strings.trim_right_space(strings.trim_prefix(line, "│")))
	testing.expectf(t, strings.to_string(b) == want, "%s\nis drawn as\n%s\nand not\n%s", source, got, want, loc = loc)
}

@(test)
flowcharts_are_drawn :: proc(t: ^testing.T) {
	expect_drawn(t, "graph TD\nA[One] --> B(Two)", `  ┌─────┐
  │ One │
  └─────┘
     │
     ▼
  ╭─────╮
  │ Two │
  ╰─────╯
`)
	expect_drawn(t, "flowchart LR\nA --> |yes| B{\"C [x]\"}; A --> D", `                 ╱───────╲
       ┌─ yes ──▶│ C [x] │
 ┌───┐ │         ╲───────╱
 │ A │─┤
 └───┘ │         ┌───┐
       └────────▶│ D │
                 └───┘
`)
	// One that goes back has its head where it ends, and what is straight stays so.
	expect_drawn(t, "graph BT\nB[(B)] ==> A; A -.-> C((C)); C --o A", `   ┌───────────┐
   │     A     │
   └───────────┘
       ▲ ┆ ○
   ┏━━━┛ └┄│┄┐
   ┃       └─┆─┐
   ┃         ▼ │
 ╒═══╕   ╭───────╮
 │ B │   │   C   │
 ╘═══╛   ╰───────╯
`)
}

@(test)
what_is_not_drawn_says_why :: proc(t: ^testing.T) {
	Case :: struct {
		source, problem: string,
	}
	wide := strings.repeat("x", 80, context.temp_allocator)
	many := strings.repeat("A --> B\n", 121, context.temp_allocator)
	cases := []Case {
		{"pie\n\"a\": 1", "this kind is not drawn"},
		{"", "there is nothing to draw"},
		{"%% only this", "there is nothing to draw"},
		{"graph TD", "there is nothing to draw"},
		{"graph TD\nsubgraph x\nA\nend", "groups (subgraph) are not drawn"},
		{"graph TD\nA -->", "not understood: A -->"},
		{"graph TD\nA[open --> B", "not understood: A[open --> B"},
		{"graph XY\nA", "not understood: a direction like this"},
		{fmt.tprintf("graph TD\nA[%s]", wide), "too wide to draw"},
		{fmt.tprintf("graph TD\n%s", many), "too large to draw"},
		{"sequenceDiagram\nloop x\nA->>B: y", "a block has no end"},
		{"sequenceDiagram\nend", "not understood: end"},
		{"sequenceDiagram\nhello", "not understood: hello"},
		{fmt.tprintf("sequenceDiagram\nparticipant A as %s", wide), "too wide to draw"},
		{"xychart-beta horizontal\nbar [1]", "horizontal charts are not drawn"},
		{"xychart-beta\nbar [1, two]", "not understood: bar [1, two]"},
		{"xychart-beta\nbar [1, inf]", "not understood: bar [1, inf]"},
		{"xychart-beta\nbar [1, -2]", "bars below zero are not drawn"},
		{"xychart-beta\ntitle x", "there is nothing to draw"},
		{fmt.tprintf("xychart-beta\nx-axis [%s]\nbar [1]", wide), "too wide to draw"},
	}
	for c in cases {
		got := drawn(c.source, rows = 140)
		first, _, _ := strings.partition(got, "\n")
		testing.expectf(t, strings.contains(first, fmt.tprintf("mermaid · %s", c.problem)), "%q: %s", c.source, got)
	}
}

@(test)
sequences_are_drawn :: proc(t: ^testing.T) {
	expect_drawn(t, "sequenceDiagram\nparticipant A as Ann\nA->>B: hello\nB-->>A: hi there\nB->>B: think\nNote over A,B: done", ` ┌─────┐      ┌───┐
 │ Ann │      │ B │
 └─────┘      └───┘
    ┆   hello   ┆
    ├──────────▶┤
    ┆  hi there ┆
    ├◀┄┄┄┄┄┄┄┄┄┄┤
    ┆           ├──╮ think
    ┆           ◀──╯
    ┆   done    ┆
    ┆           ┆
`)
}

@(test)
charts_are_drawn :: proc(t: ^testing.T) {
	got := drawn("xychart-beta\ntitle \"Sales [x]\"\nx-axis [\"a, b\", c]\ny-axis 0 --> 10\nbar [10, 2.5]\nline [0, 10]")
	for part in ([]string{"Sales [x]", "10 │", " 5 │", " 0 └", "a, b", "■ bar 1  ━ line 2", "█"}) {
		testing.expectf(t, strings.contains(got, part), "no %q in\n%s", part, got)
	}
	// The second bar is a quarter as high as the first.
	testing.expect_value(t, strings.count(got, "▄"), 9)
	// Numbers that are all the same, or out of the range that was asked for.
	for source in ([]string{"bar [0, 0]", "line [-1, -1]", "y-axis 5 --> 6\nbar [1, 9]", "line [1e300, 1e308]", "line [1]"}) {
		got = drawn(fmt.tprintf("xychart-beta\n%s", source), room = 3)
		testing.expectf(t, strings.contains(got, "chart ─"), "%s: %s", source, got)
	}
}

// Following the lines from every box leads to just those boxes that the source
// says, whatever crosses on the way.
@(test)
lines_lead_where_the_source_says :: proc(t: ^testing.T) {
	NODES :: 9
	drawings := 0
	for _ in 0 ..< 150 {
		defer free_all(context.temp_allocator)
		nodes := 2 + rand.int_max(NODES - 1)
		wanted: [NODES][NODES]bool
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintln(&b, "graph TD")
		for _ in 0 ..< 1 + rand.int_max(nodes + 3) {
			from := rand.int_max(nodes - 1)
			to := from + 1 + rand.int_max(nodes - from - 1)
			wanted[from][to] = true
			line := rand.choice([]string{"-->", "-->", "-->", "==>", "-.->"})
			fmt.sbprintfln(&b, "n%d %s n%d", from, line, to)
		}
		source := strings.to_string(b)
		got := drawn(source, 150, 150, room = 15)
		if !strings.contains(got, "╭─ flowchart") do continue // it says why
		drawings += 1

		grid := make([dynamic][]rune, context.temp_allocator)
		for line in strings.split_lines(got, context.temp_allocator) {
			runes := utf8.string_to_runes(line, context.temp_allocator)
			append(&grid, runes[min(1, len(runes)):]) // the box
		}
		for from in 0 ..< nodes {
			reached: [NODES]bool
			row, column, found := find_node(grid[:], from)
			if !found do continue // it has no lines
			start := column
			for at(grid[:], row + 1, start) != '└' do start -= 1
			for x := start; at(grid[:], row + 1, x) != '┘'; x += 1 {
				switch at(grid[:], row + 2, x) {
				case '─', '━', '┄', '┌', '┐', '┬', '┏', '┓', '┳': // it only passes by
				case: follow(grid[:], row + 2, x, .Down, &reached)
				}
			}
			if !testing.expectf(t, reached == wanted[from], "n%d leads to %v and not %v:\n%s\n%s", from, reached, wanted[from], source, got) do return
		}
	}
	testing.expectf(t, drawings > 120, "only %d of 150 are drawn", drawings)
}

@(private = "file")
Way :: enum {
	Down,
	Left,
	Right,
}

@(private = "file")
at :: proc(grid: [][]rune, row, column: int) -> rune {
	if row >= len(grid) || column < 0 || column >= len(grid[row]) do return ' '
	return grid[row][column]
}

@(private = "file")
find_node :: proc(grid: [][]rune, node: int) -> (row, column: int, found: bool) {
	for line, r in grid do for c in 0 ..< len(line) - 1 {
		if line[c] == 'n' && line[c + 1] == rune('0' + node) do return r, c, true
	}
	return
}

@(private = "file")
follow :: proc(grid: [][]rune, row, column: int, way: Way, reached: ^[9]bool) {
	c := at(grid, row, column)
	down, left, right: bool
	switch c {
	case '▼':
		start := column
		for at(grid, row + 2, start) != '│' do start -= 1 // the side of the node
		for at(grid, row + 2, start) != 'n' do start += 1
		reached[at(grid, row + 2, start + 1) - '0'] = true
		return
	case '│', '┃', '┆': down, left, right = way == .Down, way == .Left, way == .Right // or it is crossed
	case '─', '━', '┄', '┴', '┻', '┘', '└', '┛', '┗': left, right = true, true
	case '┐', '┌', '┓', '┏': down = true
	case '┤', '├', '┼', '┬', '┫', '┣', '╋', '┳': down, left, right = true, true, true
	case: return
	}
	switch c {
	case '┘', '┛', '┤', '┫': right = false
	case '└', '┗', '├', '┣': left = false
	}
	if down do follow(grid, row + 1, column, .Down, reached)
	if left && way != .Right do follow(grid, row, column - 1, .Left, reached)
	if right && way != .Left do follow(grid, row, column + 1, .Right, reached)
}

// Whatever stands in a diagram, and however narrow the screen is, it is drawn
// or it says why not.
@(test)
any_source_is_safe :: proc(t: ^testing.T) {
	Kind :: struct {
		heads, parts: []string,
	}
	KINDS := []Kind {
		{
			{"graph TD\n", "graph LR\n", "flowchart BT\n", "flowchart RL\n"},
			{
				"A --> B\n", "B -- t --> C[x]\n", "D{y<br>z} ==> A\n", "E((漢字)) & A -.-> F[\"a;b\"] & B\n", "C <--> D\n", "A --> A\n", "B --o |t| E\n",
				"D --x C --> E:::c\n", "G", " --> ", " & ", "\n",
			},
		},
		{
			{"sequenceDiagram\n"},
			{
				"A->>B: t\n", "B-->>A: a long text that goes on\n", "C-)C: u\n", "Note over A,B: n\n", "Note left of A: m\n", "Note right of C: o\n",
				"loop x\nA->>C: y\nend\n", "alt x\nC-xB:\nelse y\nA<<->>D: z<br>z\nend\n", "autonumber\n", "participant A as 漢\n", "end\n",
			},
		},
		{
			{"xychart-beta\n"},
			{
				"bar [1, 2, 3]\n", "line [3, -1]\n", "line \"n\" [1.5]\n", "x-axis [a, b, c]\n", "x-axis 1 --> 5\n", "x-axis w\n", "y-axis \"y\" 2 --> 4\n",
				"title \"t\"\n",
			},
		},
	}
	NOISE := []string{"[", "]", "\"", "\\", "e\u0301", ":", "+", "\t", "\xff", ";", "\n", "漢", "%%", "\u202e", "\x1b"}
	count := 0
	for _ in 0 ..< 600 {
		b := strings.builder_make(context.temp_allocator)
		kind := rand.choice(KINDS)
		strings.write_string(&b, rand.choice(kind.heads))
		noise := rand.int_max(2) == 0
		for _ in 0 ..< rand.int_max(10) {
			strings.write_string(&b, rand.choice(kind.parts))
			if noise && rand.int_max(4) == 0 do strings.write_string(&b, rand.choice(NOISE))
		}
		got := drawn(strings.to_string(b), 80, 8 + rand.int_max(100), room = 5)
		if strings.contains(got, "╭─ flowchart") || strings.contains(got, "╭─ sequence") || strings.contains(got, "╭─ chart") do count += 1
		free_all(context.temp_allocator)
	}
	testing.expectf(t, count > 200,"only %d are drawn", count)
}

@(test)
the_largest_diagram_is_drawn_fast :: proc(t: ^testing.T) {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprint(&b, "```mermaid\ngraph TD\n")
	for i in 0 ..< 59 do fmt.sbprintfln(&b, "n%d --> n%d", i / 2, i + 1)
	for i in 0 ..< 60 do fmt.sbprintfln(&b, "n%d --> n%d", i / 3, min(i + 1, 59))
	fmt.sbprint(&b, "```\n")
	s: Stage
	show(&s, "")
	defer stop(&s)
	look := markup.look_of(&s.e, s.e.current, "")
	look.width = 400
	best := time.Duration(max(i64))
	for _ in 0 ..< 5 {
		pieces: [dynamic]markup.Piece
		begin := time.tick_now()
		markup.refresh(&pieces, strings.to_string(b), look)
		best = min(best, time.tick_since(begin))
		testing.expect_value(t, len(pieces), 1)
		markup.pieces_free(&pieces)
	}
	fmt.printfln("a diagram of 60 nodes and 119 lines: %v", best)
}

@(test)
typing_opens_a_diagram :: proc(t: ^testing.T) {
	s: Stage
	SOURCE :: "a\n\n```mermaid\ngraph TD\nA --> B\n```"
	show(&s, SOURCE)
	defer stop(&s)
	testing.expect(t, strings.contains(shown(&s), "│ A │"))
	testkit.press(&s, "/graph\r")
	testing.expect(t, strings.contains(shown(&s), "│ A │")) // the cursor alone does not
	testkit.press(&s, "a")
	testing.expect(t, strings.has_prefix(shown(&s), "a\n\n╭─ mermaid ─"))
	testing.expect(t, strings.contains(shown(&s), "│ A --> B"))
	testkit.press(&s, "\x1b")
	testing.expect(t, strings.contains(shown(&s), "│ A │"))
	testing.expect_value(t, testkit.text(&s), SOURCE + "\n\nend")
	editor.set_size(&s.e, 40, 12) // the next look at it comes with the next frame
	editor.draw(&s.e)
}
