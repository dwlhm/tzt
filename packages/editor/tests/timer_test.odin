package editor_tests

import "core:testing"
import "core:time"
import "tzt:editor"

@(private = "file")
Fired :: struct {
	order: [8]int,
	count: int,
}

@(private = "file")
note :: proc($id: int) -> proc(e: ^editor.Editor, data: rawptr) {
	return proc(e: ^editor.Editor, data: rawptr) {
		f := (^Fired)(data)
		f.order[f.count] = id
		f.count += 1
	}
}

@(test)
timers_live_side_by_side :: proc(t: ^testing.T) {
	e: editor.Editor
	testing.expect(t, editor.init(&e))
	defer editor.destroy(&e)
	f: Fired

	testing.expect_value(t, editor.timeout_ms(&e), i32(-1))
	editor.tick(&e, force = true)

	editor.schedule_timer(&e, "far", 60_000, note(1), &f)
	editor.schedule_timer(&e, "near", 1_000, note(2), &f)
	near := editor.timeout_ms(&e)
	testing.expectf(t, near > 0 && near <= 1_000, "the nearest deadline counts: %d", near)

	// Only the timer that is armed again starts over.
	editor.schedule_timer(&e, "near", 90_000, note(3), &f)
	far := editor.timeout_ms(&e)
	testing.expectf(t, far > 50_000 && far <= 60_000, "far kept its deadline: %d", far)

	editor.tick(&e)
	testing.expect_value(t, f.count, 0)
	editor.tick(&e, force = true)
	testing.expect_value(t, f.count, 2)
	testing.expect_value(t, f.order[0], 1)
	testing.expect_value(t, f.order[1], 3)
	testing.expect_value(t, editor.timeout_ms(&e), i32(-1))

	editor.schedule_timer(&e, "far", 0, note(4), &f)
	editor.schedule_timer(&e, "near", 5, note(5), &f)
	editor.cancel_timer(&e, "far")
	editor.cancel_timer(&e, "never armed")
	testing.expect(t, !editor.timer_active(&e, "far") && editor.timer_active(&e, "near"))
	time.sleep(6 * time.Millisecond)
	testing.expect_value(t, editor.timeout_ms(&e), i32(0))
	editor.tick(&e)
	testing.expect_value(t, f.count, 3)
	testing.expect_value(t, f.order[2], 5)
}

@(test)
a_timer_may_arm_and_cancel_timers :: proc(t: ^testing.T) {
	e: editor.Editor
	testing.expect(t, editor.init(&e))
	defer editor.destroy(&e)
	f: Fired

	// It arms itself again: that is for the next tick, not a loop.
	again :: proc(e: ^editor.Editor, data: rawptr) {
		(^Fired)(data).count += 1
		editor.schedule_timer(e, "again", 0, again, data)
	}
	editor.schedule_timer(&e, "again", 0, again, &f)
	editor.tick(&e)
	testing.expect_value(t, f.count, 1)
	testing.expect_value(t, editor.timeout_ms(&e), i32(0))
	editor.tick(&e)
	testing.expect_value(t, f.count, 2)
	editor.cancel_timer(&e, "again")

	// It cancels one that is due in the same tick, itself, and arms enough new
	// ones to move the others in memory.
	f = {}
	editor.schedule_timer(&e, "first", 0, proc(e: ^editor.Editor, data: rawptr) {
		(^Fired)(data).count += 1
		editor.cancel_timer(e, "second")
		editor.cancel_timer(e, "first")
		for name in ([]string{"a", "b", "c", "d", "e", "f", "g", "h", "i", "j"}) {
			editor.schedule_timer(e, name, 60_000, again, data)
		}
	}, &f)
	time.sleep(time.Millisecond)
	editor.schedule_timer(&e, "second", 0, note(9), &f)
	editor.tick(&e)
	testing.expect_value(t, f.count, 1)
	testing.expect(t, !editor.timer_active(&e, "first") && !editor.timer_active(&e, "second"))
	testing.expect(t, editor.timer_active(&e, "a") && editor.timer_active(&e, "j"))
}
