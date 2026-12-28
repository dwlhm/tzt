package editor_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "tzt:editor"
import "tzt:testkit"

// A feature may close a document while the editor waits for something about it.

@(test)
a_document_closed_while_it_is_loaded_again :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "closed-reload")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a", "text\n")
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.open(&k, fmt.tprintf("%s/a", dir))
	testkit.send(&k, ":e!\r")
	testing.expect(t, editor.close_document(&k.e, k.e.current))
	testkit.press(&k, "")
	testing.expect(t, k.e.message.error && strings.contains(k.e.message.text, "was closed"), k.e.message.text)
	testing.expect(t, !k.e.hold.active)
	testing.expect_value(t, testkit.text(&k), "")
}

@(test)
a_document_closed_before_the_yes :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "closed-consent")
	defer testkit.discard(dir)
	testkit.write(t, dir, "a", "text\n")
	k: testkit.Kit
	testkit.start(&k)
	defer testkit.stop(&k)
	testkit.open(&k, dir)
	testkit.press(&k, "ccb\x1b:w\r")
	testing.expect(t, k.e.consent.active)
	testing.expect(t, editor.close_document(&k.e, k.e.current))
	testkit.press(&k, "y")
	testing.expect(t, k.e.message.error && strings.contains(k.e.message.text, "was closed"), k.e.message.text)
	testing.expect(t, !k.e.consent.active)
	testing.expect_value(t, testkit.content(dir, "a"), "text\n")
}
