package editor

// A program that needs the terminal for itself. The host lends it the terminal
// before the next frame, and waits until it is over.

import "core:strings"

Outside :: struct {
	command:     []string, // none: nothing is to run
	environment: []string, // NAME=value, besides that of the editor
	directory:   string,
	data:        rawptr,
	done:        Outside_Done,
}

// Outside_Done gets "" when the program ended well, or else what went wrong.
Outside_Done :: proc(e: ^Editor, data: rawptr, problem: string)

// run_outside has command run in the terminal of the person. data must live
// until done is called.
run_outside :: proc(e: ^Editor, command, environment: []string, directory: string, data: rawptr, done: Outside_Done) {
	if len(e.outside.command) > 0 {
		done(e, data, "another program waits for the terminal")
		return
	}
	copied :: proc(list: []string) -> []string {
		all := make([]string, len(list))
		for text, i in list do all[i] = strings.clone(text)
		return all
	}
	e.outside = {copied(command), copied(environment), strings.clone(directory), data, done}
}

// outside_over is for the host, once the program has ended.
outside_over :: proc(e: ^Editor, problem: string) {
	o := e.outside
	_free_outside(e)
	e.display.unknown = true
	o.done(e, o.data, problem)
}

@(private)
_free_outside :: proc(e: ^Editor) {
	for text in e.outside.command do delete(text)
	for text in e.outside.environment do delete(text)
	delete(e.outside.command)
	delete(e.outside.environment)
	delete(e.outside.directory)
	e.outside = {}
}
