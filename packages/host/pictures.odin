package host

// Pictures in the terminal, with the kitty graphics protocol. The text says
// where they are, so here the terminal is only asked whether it can do that,
// and given the pixels.

import "core:encoding/base64"
import "core:fmt"
import "core:strings"
import "core:sys/posix"
import "tzt:editor"
import "tzt:keys"

// TERMINALS are those known to show a picture where the text says. Others know
// only a part of the protocol, and would show that text.
@(private)
TERMINALS :: [?]string{"kitty", "ghostty"}

// Every terminal answers the last part, so after that nothing more will come.
@(private)
ASK_KIND :: "\x1b[c"
@(private)
ASK_NAME :: "\x1b[>0q" + ASK_KIND
@(private)
ASK_PICTURE :: "\x1b_Gi=1,s=1,v=1,a=q,t=d,f=24;AAAA\x1b\\" + ASK_KIND

// A part is what goes into one sequence, whose limit is 4096 bytes of text.
// PARTS go out each time around the loop, so that keys are answered between.
@(private)
PART :: 3072
@(private)
PARTS :: 16

@(private)
Question :: enum {
	None,
	Name,
	Picture,
	Over,
}

@(private)
Pictures :: struct {
	question: Question,
	yes:      bool, // the answer so far
	sent:     int, // bytes of the first upload in the queue
}

// Which pictures the terminal has, for _leave.
@(private)
given: [256]bool

// _ask asks the next question when a picture was wanted.
@(private)
_ask :: proc(p: ^Pictures, e: ^editor.Editor, decoder: ^keys.Decoder) {
	if p.question != .None || !e.graphics.wanted do return
	p.question = .Name
	decoder.asked = true
	_send(transmute([]u8)string(ASK_NAME))
}

@(private)
_answered :: proc(p: ^Pictures, e: ^editor.Editor, decoder: ^keys.Decoder, reply: string) {
	switch {
	case strings.has_prefix(reply, keys.REPLY_NAME):
		name := strings.to_lower(reply[len(keys.REPLY_NAME):], context.temp_allocator)
		for known in TERMINALS do if strings.has_prefix(name, known) do p.yes = true
	case strings.has_prefix(reply, keys.REPLY_PICTURE):
		p.yes = strings.has_suffix(reply, ";OK")
	case p.question == .Name && p.yes:
		p.question, p.yes = .Picture, false
		_send(transmute([]u8)string(ASK_PICTURE))
	case:
		p.question = .Over
		decoder.asked = false
		editor.set_graphics(e, p.yes)
	}
}

// _send_pictures sends some of what is in the queue. Between the parts of one
// picture there may be text, but nothing about another picture.
@(private)
_send_pictures :: proc(p: ^Pictures, e: ^editor.Editor) {
	queue := &e.graphics.queue
	if len(queue) == 0 do return
	b := strings.builder_make(context.temp_allocator)
	for _ in 0 ..< PARTS {
		if len(queue) == 0 do break
		u := queue[0]
		if len(u.pixels) == 0 {
			_write_forget(&b, u.id)
			given[u.id] = false
			ordered_remove(queue, 0)
			continue
		}
		part := u.pixels[p.sent:min(p.sent + PART, len(u.pixels))]
		strings.write_string(&b, "\x1b_G")
		if p.sent == 0 {
			given[u.id] = true
			fmt.sbprintf(&b, "a=T,U=1,q=2,f=32,i=%d,s=%d,v=%d,c=%d,r=%d,", u.id, u.width, u.height, u.columns, u.rows)
		}
		p.sent += len(part)
		more := p.sent < len(u.pixels)
		encoded, _ := base64.encode(part, allocator = context.temp_allocator)
		fmt.sbprintf(&b, "m=%d;%s\x1b\\", int(more), encoded)
		if more do continue
		p.sent = 0
		delete(u.pixels)
		ordered_remove(queue, 0)
	}
	_send(b.buf[:])
}

@(private)
_write_forget :: proc(b: ^strings.Builder, id: u8) {
	fmt.sbprintf(b, "\x1b_Ga=d,d=I,q=2,i=%d\x1b\\", id)
}

// _forget_pictures runs when the process may be about to die. The first
// sequence ends a picture that was half sent.
@(private)
_forget_pictures :: proc "contextless" () {
	START :: "\x1b_Ga=d,d=I,q=2,i="
	END :: "\x1b\\"
	first := true
	for there, id in given do if there {
		if first {
			HALF :: "\x1b_Gm=0;" + END
			posix.write(OUT, raw_data(string(HALF)), len(HALF))
			first = false
		}
		text: [len(START) + 3 + len(END)]u8
		copy(text[:], START)
		size := len(START)
		for unit in ([3]int{100, 10, 1}) do if id >= unit {
			text[size] = u8('0' + id / unit % 10)
			size += 1
		}
		size += copy(text[size:], END)
		posix.write(OUT, &text[0], uint(size))
	}
	given = {}
}
