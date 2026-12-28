package picture

// Pictures as text: for a terminal that draws the pixels itself, the characters
// that say where, and for others half blocks in two colours.

import "core:strings"
import "core:unicode/utf8"

// The terminal puts its picture where this character stands.
@(private)
HOLDER :: rune(0x10eeee)

// Marks that say which row and column of the picture a cell is, in the order
// that the kitty graphics protocol gives them.
@(private)
MARKS := [MAX_COLUMNS]rune {
	0x0305, 0x030D, 0x030E, 0x0310, 0x0312, 0x033D, 0x033E, 0x033F, 0x0346, 0x034A, 0x034B, 0x034C, 0x0350, 0x0351, 0x0352, 0x0357,
	0x035B, 0x0363, 0x0364, 0x0365, 0x0366, 0x0367, 0x0368, 0x0369, 0x036A, 0x036B, 0x036C, 0x036D, 0x036E, 0x036F, 0x0483, 0x0484,
	0x0485, 0x0486, 0x0487, 0x0592, 0x0593, 0x0594, 0x0595, 0x0597, 0x0598, 0x0599, 0x059C, 0x059D, 0x059E, 0x059F, 0x05A0, 0x05A1,
	0x05A8, 0x05A9, 0x05AB, 0x05AC, 0x05AF, 0x05C4, 0x0610, 0x0611, 0x0612, 0x0613, 0x0614, 0x0615, 0x0616, 0x0617, 0x0657, 0x0658,
	0x0659, 0x065A, 0x065B, 0x065D, 0x065E, 0x06D6, 0x06D7, 0x06D8, 0x06D9, 0x06DA, 0x06DB, 0x06DC, 0x06DF, 0x06E0, 0x06E1, 0x06E2,
	0x06E4, 0x06E7, 0x06E8, 0x06EB, 0x06EC, 0x0730, 0x0732, 0x0733, 0x0735, 0x0736, 0x073A, 0x073D, 0x073F, 0x0740, 0x0741, 0x0743,
	0x0745, 0x0747, 0x0749, 0x074A, 0x07EB, 0x07EC, 0x07ED, 0x07EE, 0x07EF, 0x07F0, 0x07F1, 0x07F3, 0x0816, 0x0817, 0x0818, 0x0819,
	0x081B, 0x081C, 0x081D, 0x081E, 0x081F, 0x0820, 0x0821, 0x0822, 0x0823, 0x0825, 0x0826, 0x0827, 0x0829, 0x082A, 0x082B, 0x082C,
	0x082D, 0x0951, 0x0953, 0x0954, 0x0F82, 0x0F83, 0x0F86, 0x0F87, 0x135D, 0x135E, 0x135F, 0x17DD,
}

// MAX_COLUMNS is the most cells a picture can be wide, and high.
MAX_COLUMNS :: 140

// holders returns the text of a row that shows that row of a picture. The
// terminal knows which picture by the colour of the text.
holders :: proc(row, columns: int, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	for column in 0 ..< columns {
		strings.write_rune(&b, HOLDER)
		strings.write_rune(&b, MARKS[row])
		strings.write_rune(&b, MARKS[column])
	}
	return strings.to_string(b)
}

// is_holder tells whether text is from holders.
is_holder :: proc(text: string) -> bool {
	r, _ := utf8.decode_rune(text)
	return r == HOLDER
}

// Half is one cell: two colours of the palette of 256, -1 where nothing is.
Half :: struct {
	upper, lower: int,
}

// half returns the cell at row and column of a picture made of halves.
half :: proc(p: Picture, row, column: int) -> Half {
	color :: proc(p: Picture, x, y: int) -> int {
		pixel := p.pixels[(y * p.width + x) * 4:][:4]
		return nearest({int(pixel[0]), int(pixel[1]), int(pixel[2])}) if pixel[3] >= 128 else -1
	}
	return {color(p, column, 2 * row), color(p, column, 2 * row + 1)}
}

// nearest returns the colour of the palette of 256 that is most like color. The
// first 16 are left out, since people choose those.
nearest :: proc(color: [3]int) -> int {
	STEPS := [6]int{0, 95, 135, 175, 215, 255}
	distance :: proc(a, b: [3]int) -> int {
		d := a - b
		return d.x * d.x + d.y * d.y + d.z * d.z
	}
	index, cube: [3]int
	for c, i in color {
		for step, j in STEPS do if abs(step - c) < abs(STEPS[index[i]] - c) do index[i] = j
		cube[i] = STEPS[index[i]]
	}
	gray := clamp((color.x + color.y + color.z - 24 + 15) / 30, 0, 23)
	level := 8 + 10 * gray
	if distance(color, {level, level, level}) < distance(color, cube) do return 232 + gray
	return 16 + 36 * index.x + 6 * index.y + index.z
}
