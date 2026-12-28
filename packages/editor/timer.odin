package editor

// Single-shot timers that live side by side, each under its own name. Nothing
// runs while they wait: the host sleeps until the nearest deadline.

import "core:strings"
import "core:time"

@(private)
Timer :: struct {
	name:     string, // owned; the slot stays, so arming it again does not allocate
	active:   bool,
	armed:    u64, // counts every arming, so a tick can tell older timers from newer
	deadline: time.Tick,
	run:      proc(e: ^Editor, data: rawptr),
	data:     rawptr,
}

// schedule_timer calls run once, delay_ms from now. Arming a name that is
// already waiting starts its wait again and leaves the other timers alone.
// Every name used is kept until the editor ends: use constants.
schedule_timer :: proc(e: ^Editor, name: string, delay_ms: int, run: proc(e: ^Editor, data: rawptr), data: rawptr) {
	assert(run != nil, "editor: a timer needs something to run")
	timer := _find_timer(e, name)
	if timer == nil {
		append(&e.timers, Timer{name = strings.clone(name)})
		timer = &e.timers[len(e.timers) - 1]
	}
	e.timers_armed += 1
	timer.active = true
	timer.armed = e.timers_armed
	timer.deadline = time.tick_add(time.tick_now(), time.Duration(max(delay_ms, 0)) * time.Millisecond)
	timer.run, timer.data = run, data
}

// cancel_timer does nothing when name is not waiting.
cancel_timer :: proc(e: ^Editor, name: string) {
	if timer := _find_timer(e, name); timer != nil do timer.active = false
}

timer_active :: proc(e: ^Editor, name: string) -> bool {
	timer := _find_timer(e, name)
	return timer != nil && timer.active
}

// timeout_ms returns milliseconds until the nearest timer fires, or -1 if
// none is waiting.
timeout_ms :: proc(e: ^Editor) -> i32 {
	next := _next_timer(e, max(u64))
	if next == nil do return -1
	left := time.tick_diff(time.tick_now(), next.deadline)
	if left <= 0 do return 0
	return i32(min((left + time.Millisecond - 1) / time.Millisecond, time.Duration(max(i32))))
}

// tick fires the timers whose deadline has passed, or with force all of them,
// the earliest first. A timer armed by one that fires waits for the next tick,
// so none can keep the editor busy by arming itself again.
tick :: proc(e: ^Editor, force := false) {
	before := e.timers_armed
	fired := false
	for {
		timer := _next_timer(e, before)
		if timer == nil || !force && time.tick_diff(time.tick_now(), timer.deadline) > 0 do break
		timer.active = false
		fired = true
		// run may arm new names, which moves the timers: timer is not used again.
		timer.run(e, timer.data)
	}
	if fired do _settle(e)
}

// _next_timer returns the waiting timer with the nearest deadline among those
// armed no later than armed, or nil.
@(private)
_next_timer :: proc(e: ^Editor, armed: u64) -> (next: ^Timer) {
	for &timer in e.timers {
		if !timer.active || timer.armed > armed do continue
		if next == nil || time.tick_diff(timer.deadline, next.deadline) > 0 do next = &timer
	}
	return
}

@(private)
_find_timer :: proc(e: ^Editor, name: string) -> ^Timer {
	for &timer in e.timers do if timer.name == name do return &timer
	return nil
}

@(private)
_destroy_timers :: proc(e: ^Editor) {
	for timer in e.timers do delete(timer.name)
	delete(e.timers)
}
