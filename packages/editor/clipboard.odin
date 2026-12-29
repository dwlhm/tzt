package editor

// The clipboard of the system belongs to the terminal: the host gives it text
// and asks it for text. The answer comes later or never, as the terminal may
// ask the person first. Until then keys are held back.

@(private)
CLIPBOARD_TIMER :: "clipboard"

// Most terminals answer at once. After NOTICE_MS it is said what keys wait
// for, and after GIVE_UP_MS more the wait ends.
@(private)
CLIPBOARD_NOTICE_MS :: 300
@(private)
CLIPBOARD_GIVE_UP_MS :: 15_000

Clipboard_Read :: struct {
	wanted: bool, // the host has yet to ask the terminal
	ticket: u64, // of the hold
	cancel: bool,
	use:    Use_Clipboard,
	data:   rawptr,
}

// Use_Clipboard gets what the clipboard has. text is valid during the call.
Use_Clipboard :: proc(e: ^Editor, data: rawptr, text: string)

// read_clipboard calls use when the terminal told what its clipboard has, and
// never when it does not. It reports whether it could ask.
read_clipboard :: proc(e: ^Editor, use: Use_Clipboard, data: rawptr) -> bool {
	r := &e.clipboard_read
	if e.hold.active {
		fail(e, "Still waiting for something else")
		return false
	}
	r^ = {wanted = true, use = use, data = data}
	r.ticket = hold(e, &r.cancel, proc(data: rawptr) {
		e := (^Editor)(data)
		e.clipboard_read.wanted = false
		cancel_timer(e, CLIPBOARD_TIMER)
	}, e)
	schedule_timer(e, CLIPBOARD_TIMER, CLIPBOARD_NOTICE_MS, proc(e: ^Editor, _: rawptr) {
		say(e, "Waiting for the terminal to give its clipboard (Esc gives up)")
		schedule_timer(e, CLIPBOARD_TIMER, CLIPBOARD_GIVE_UP_MS, _give_up_clipboard, nil)
	}, nil)
	return true
}

// reads_clipboard tells whether the terminal may still answer.
reads_clipboard :: proc(e: ^Editor) -> bool {
	return e.hold.active && e.hold.ticket == e.clipboard_read.ticket
}

// clipboard_came takes the answer of the terminal, then the keys held back.
clipboard_came :: proc(e: ^Editor, text: string) {
	r := e.clipboard_read
	if !unhold(e, r.ticket) do return
	cancel_timer(e, CLIPBOARD_TIMER)
	e.message.text = ""
	r.use(e, r.data, text)
	_settle(e)
	_release_held(e)
}

// What was typed meanwhile was meant for the text with the paste in it.
@(private)
_give_up_clipboard :: proc(e: ^Editor, _: rawptr) {
	if !unhold(e, e.clipboard_read.ticket) do return
	e.clipboard_read.wanted = false
	_drop_held(e)
	fail(e, "The terminal did not give its clipboard: paste with its own key in Insert mode")
}
