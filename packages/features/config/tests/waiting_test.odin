package config_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

// start_mapped opens dir/a with one map. In to, DIR stands for dir.
@(private = "file")
start_mapped :: proc(t: ^testing.T, k: ^testkit.Kit, dir, from, to: string) {
	testkit.write(t, dir, "a", "one\n")
	testkit.write(t, dir, "b", "two\n")
	target, _ := strings.replace_all(to, "DIR", dir, context.temp_allocator)
	testkit.write(t, dir, "config", fmt.tprintf("map NORMAL %s %s\n", from, target))
	os.set_env("TZT_CONFIG", fmt.tprintf("%s/config", dir))
	testkit.start(k)
	os.unset_env("TZT_CONFIG")
	testkit.open(k, fmt.tprintf("%s/a", dir))
}

@(private = "file")
expect_b :: proc(t: ^testing.T, k: ^testkit.Kit, text: string) {
	testing.expect(t, strings.has_suffix(k.e.current.path, "/b"), k.e.current.path)
	testing.expect_value(t, testkit.text(k), text)
	for d in k.e.documents do testing.expect(t, !strings.has_suffix(d.path, "/a") || !editor.modified(d), "a was changed")
}

@(test)
a_map_may_wait_twice :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "map-twice")
	defer testkit.discard(dir)
	k: testkit.Kit
	start_mapped(t, &k, dir, "X", "]h]h")
	defer testkit.stop(&k)
	testkit.press(&k, "X")
	testing.expect(t, !k.e.hold.active)
}

@(test)
the_rest_of_a_map_waits_for_the_document :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "map-wait")
	defer testkit.discard(dir)
	k: testkit.Kit
	start_mapped(t, &k, dir, "X", ":e<Space>DIR/b<CR>x")
	defer testkit.stop(&k)
	testkit.press(&k, "X")
	expect_b(t, &k, "wo\n")
}

// What was typed while the editor waits comes after the map.
@(test)
keys_after_a_map_stay_after_it :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "map-order")
	defer testkit.discard(dir)
	k: testkit.Kit
	start_mapped(t, &k, dir, "X", ":e<Space>DIR/b<CR>x")
	defer testkit.stop(&k)
	testkit.press(&k, "Xiab") // no Escape: it would end the wait
	expect_b(t, &k, "abwo\n")
}

// The x that waited is not the map again.
@(test)
a_map_with_its_own_key_ends :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "map-self")
	defer testkit.discard(dir)
	k: testkit.Kit
	start_mapped(t, &k, dir, "x", ":e<Space>DIR/b<CR>x")
	defer testkit.stop(&k)
	testkit.press(&k, "x")
	expect_b(t, &k, "wo\n")
}
