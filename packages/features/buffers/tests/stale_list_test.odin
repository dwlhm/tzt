package buffers_tests

import "core:testing"
import "tzt:editor"
import "tzt:testkit"

// A line of an old list whose document is closed leads nowhere, also when
// another document has the address of the closed one by now.
@(test)
an_old_list_does_not_open_another_document :: proc(t: ^testing.T) {
	reuse: testkit.Reuse
	context.allocator = testkit.reuse_begin(&reuse)
	k: testkit.Kit
	testkit.start(&k)
	closed := editor.new_scratch(&k.e, "[one]", {}, nil, nil)
	testkit.press(&k, ":ls\r")
	list := k.e.current

	reuse.used = 0
	editor.close_document(&k.e, closed)
	d := editor.new_scratch(&k.e, "[two]", {}, nil, nil)
	testing.expect(t, d == closed && reuse.used == 1, "the test needs the same address")
	editor.show(&k.e, list)
	testkit.press(&k, "gg/one\r\r")
	testing.expect(t, k.e.current != d, "the list opened a document it does not name")

	testkit.stop(&k)
	testkit.reuse_end(&reuse)
}
