package diff_tests

import "core:fmt"
import "core:math/rand"
import "core:strings"
import "core:testing"
import "core:time"
import "tzt:diff"
import "tzt:rope"

@(private = "file")
Pair :: struct {
	pool:     rope.Pool,
	old, new: ^rope.Node,
}

@(private = "file")
pair :: proc(p: ^Pair, old, new: string) {
	rope.pool_init(&p.pool)
	p.old = rope.from_bytes(&p.pool, transmute([]u8)old)
	p.new = rope.from_bytes(&p.pool, transmute([]u8)new)
}

@(private = "file")
drop :: proc(p: ^Pair) {
	rope.release(&p.pool, p.old)
	rope.release(&p.pool, p.new)
	rope.pool_destroy(&p.pool)
}

@(private = "file")
lines_of :: proc(text: string) -> []string {
	if text == "" do return nil
	return strings.split(strings.trim_suffix(text, "\n"), "\n", context.temp_allocator)
}

// check_hunks makes new out of old with the hunks, and looks at their form.
@(private = "file")
check_hunks :: proc(t: ^testing.T, old, new: string, hunks: []diff.Hunk, loc := #caller_location) {
	a, b := lines_of(old), lines_of(new)
	made := make([dynamic]string, context.temp_allocator)
	at := 0
	for h, i in hunks {
		testing.expect(t, h.old_end > h.old_start || h.new_end > h.new_start, "an empty hunk", loc = loc)
		testing.expect(t, h.old_start >= at + int(i > 0), "hunks touch or are out of order", loc = loc)
		append(&made, ..a[at:h.old_start])
		testing.expect_value(t, len(made), h.new_start, loc)
		append(&made, ..b[h.new_start:h.new_end])
		at = h.old_end
	}
	append(&made, ..a[at:])
	got := strings.join(made[:], "\n", context.temp_allocator)
	want := strings.join(b, "\n", context.temp_allocator)
	testing.expect(t, got == want && len(made) == len(b), "the hunks do not lead to the new text", loc = loc)
}

@(test)
small_texts :: proc(t: ^testing.T) {
	Case :: struct {
		old, new: string,
		want:     []diff.Hunk,
	}
	cases := []Case {
		{"", "", {}},
		{"a\n", "a\n", {}},
		{"a", "a\n", {}},
		{"", "a\n", {{0, 0, 0, 1}}},
		{"a\n", "", {{0, 1, 0, 0}}},
		{"", "\n", {{0, 0, 0, 1}}},
		{"a\nb\nc\n", "a\nX\nc\n", {{1, 2, 1, 2}}},
		{"a\nb\nc\n", "b\nc\n", {{0, 1, 0, 0}}},
		{"a\nb\nc\n", "a\nb\n", {{2, 3, 2, 2}}},
		{"a\nb\nc\nd\ne\n", "a\nc\nd\nX\ne\n", {{1, 2, 1, 1}, {4, 4, 3, 4}}},
		{"a\r\n", "a\n", {{0, 1, 0, 1}}},
	}
	for c in cases {
		p: Pair
		pair(&p, c.old, c.new)
		defer drop(&p)
		hunks := diff.compare(p.old, p.new, context.temp_allocator)
		check_hunks(t, c.old, c.new, hunks)
		testing.expectf(t, fmt.tprint(hunks) == fmt.tprint(c.want), "%q to %q: %v", c.old, c.new, hunks)
	}
	p: Pair
	pair(&p, "a\n", "a")
	defer drop(&p)
	testing.expect(t, diff.final_break_differs(p.old, p.new))
	testing.expect(t, !diff.final_break_differs(p.old, p.old))
}

@(test)
random_texts_lead_to_the_new_one :: proc(t: ^testing.T) {
	state := rand.create(7)
	context.random_generator = rand.default_random_generator(&state)
	for round in 0 ..< 300 {
		words := 2 + rand.int_max(6) if round % 3 != 0 else 5000
		text :: proc(words: int) -> string {
			b := strings.builder_make(context.temp_allocator)
			for _ in 0 ..< rand.int_max(60) do fmt.sbprintf(&b, "%d\n", rand.int_max(words))
			return strings.to_string(b)
		}
		old, new := text(words), text(words)
		p: Pair
		pair(&p, old, new)
		check_hunks(t, old, new, diff.compare(p.old, p.new, context.temp_allocator))
		drop(&p)
		free_all(context.temp_allocator)
	}
}

// More changes than are looked for one by one, in a long text; and two texts
// that have nothing in common. Neither may take long.
@(test)
large_differences_stay_cheap :: proc(t: ^testing.T) {
	LINES :: 60_000
	a, b, c := strings.builder_make(), strings.builder_make(), strings.builder_make()
	defer {
		strings.builder_destroy(&a)
		strings.builder_destroy(&b)
		strings.builder_destroy(&c)
	}
	for i in 0 ..< LINES {
		fmt.sbprintf(&a, "line %d\n", i)
		if i % 20 == 0 do fmt.sbprintf(&b, "changed %d\n", i)
		else do fmt.sbprintf(&b, "line %d\n", i)
		fmt.sbprintf(&c, "other %d\n", i % 7)
	}
	begin := time.tick_now()
	p: Pair
	pair(&p, strings.to_string(a), strings.to_string(b))
	hunks := diff.compare(p.old, p.new, context.temp_allocator)
	testing.expect_value(t, len(hunks), LINES / 20)
	check_hunks(t, strings.to_string(a), strings.to_string(b), hunks)
	drop(&p)
	pair(&p, strings.to_string(a), strings.to_string(c))
	hunks = diff.compare(p.old, p.new, context.temp_allocator)
	testing.expect_value(t, len(hunks), 1)
	drop(&p)
	took := time.tick_since(begin)
	testing.expectf(t, took < 5 * time.Second, "took %v", took)
}

@(test)
it_reads_like_diff_u :: proc(t: ^testing.T) {
	p: Pair
	pair(&p, "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12\n13\n14\n15\n16\n17", "1\n2\n3\n4\nX\n6\n7\n8\n9\n10\n11\n12\n13\n14\n15\n16\n17!\nnew\n")
	defer drop(&p)
	hunks := diff.compare(p.old, p.new, context.temp_allocator)
	b := strings.builder_make(context.temp_allocator)
	rows := diff.unified(&b, p.old, p.new, hunks, context.temp_allocator)
	want := "@@ -2,7 +2,7 @@\n 2\n 3\n 4\n-5\n+X\n 6\n 7\n 8\n@@ -14,4 +14,5 @@\n 14\n 15\n 16\n-17\n\\ No newline at end of file\n+17!\n+new\n"
	testing.expect_value(t, strings.to_string(b), want)
	testing.expect_value(t, len(rows), strings.count(want, "\n"))
	for row in rows {
		line := strings.to_string(b)[row.start:row.end]
		testing.expect(t, !strings.contains(line, "\n"))
		if row.kind == .Added do testing.expect(t, line == "+X" && row.line == 4 || line == "+17!" && row.line == 16 || line == "+new" && row.line == 17)
	}

	empty: Pair
	pair(&empty, "", "a\n")
	defer drop(&empty)
	strings.builder_reset(&b)
	diff.unified(&b, empty.old, empty.new, diff.compare(empty.old, empty.new, context.temp_allocator), context.temp_allocator)
	testing.expect_value(t, strings.to_string(b), "@@ -0,0 +1,1 @@\n+a\n")
}
