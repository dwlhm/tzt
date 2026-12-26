package all_tests

import "core:math/rand"
import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:rope"
import "tzt:testkit"

// Everything a person can press without naming a file outside the scratch
// directory.
@(private = "file")
KEYS := []string {
	"h", "j", "k", "l", "w", "b", "e", "W", "B", "E", "0", "^", "$", "G", "gg", "fa", "Tb", ";", ",", "{", "}", "%",
	"d", "c", "y", ">", "<", "iw", "aw", "i(", "a{", "i\"", "ip", "ap", "x", "X", "rz", "s", "S", "D", "C", "Y", "J",
	"p", "P", "3p", "u", "u", "\x12", ".", "~", "i", "a", "I", "A", "o", "O", "v", "V", "2", "3", "zz", "zt", "zb",
	"\x04", "\x15", "\x06", "\x02", "\x1b", "\x1b", "\x1b", "\x1b", "/a\r", "?b\r", "n", "N", "*", ":3\r", "\r",
	"\x7f", "\t", "\x17", "é", "漢", "(", ")", "{", "}", "\x1b[A", "\x1b[B", "\x1b[3~", "\x1b[200~x\ry\x1b[201~",
	"\x1e", "\x03", "\"+",
}

@(private = "file")
TEXT := []string {
	"",
	"one\ntwo\n",
	"\n\n\n",
	"\tif (a) {\n\t\tb(\"c d\", 'e');\n\t}\n\nlast",
	"\xff\xfe\x00\xc3 \xe2\x82\r\n漢字 e\u0301 👨‍👩‍👧 \u202e x\n",
}

// No key sequence may break the editor, and undo always leads back.
@(test)
random_keys :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "random")
	defer testkit.discard(dir)
	for name in ([]string{"a", "b", "c"}) do testkit.write(t, dir, name, name)

	for round in 0 ..< 120 {
		k: testkit.Kit
		testkit.start(&k, 3 + rand.int_max(12), 1 + rand.int_max(40))
		listing := round % 4 == 0
		if listing do testkit.open(&k, dir)
		else do testkit.put(&k, TEXT[round % len(TEXT)])
		first := k.e.current
		original := rope.retain(first.text)
		pressed := strings.builder_make(context.temp_allocator)
		for _ in 0 ..< 250 {
			key := KEYS[rand.int_max(len(KEYS))]
			if listing && (key == "\r" || key == "-") do continue
			strings.write_string(&pressed, key)
			testkit.press(&k, key)
			editor.draw(&k.e)
			d := k.e.current
			ok := d.view.cursor >= 0 && d.view.cursor <= rope.length(d.text) && k.e.display.cursor.row < k.e.display.rows
			testing.expectf(t, ok, "cursor lost after %q", strings.to_string(pressed))
			if rope.length(d.text) > 1 << 20 do break
		}
		if k.e.current == first {
			testkit.press(&k, "\x1b\x1b")
			for _ in 0 ..< 2000 do testkit.send(&k, "u")
			size := rope.length(original)
			want := string(rope.read(original, 0, make([]u8, size, context.temp_allocator)))
			got := testkit.text(&k)
			// put itself is the first thing that is undone.
			testing.expectf(t, got == (want if listing else ""), "round %d: undo ends at %q after %q", round, got[:min(len(got), 60)], strings.to_string(pressed))
		}
		rope.release(&k.e.pool, original)
		testkit.stop(&k)
		free_all(context.temp_allocator)
	}
}
