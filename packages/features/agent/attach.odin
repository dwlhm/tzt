package agent

// Files that go along with a prompt: a picture in Markdown, ![name](path),
// sends the file itself. The agent gets it as what it can take, or else a link
// to it. All of this runs on the thread that saves the prompt.

import "core:encoding/base64"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import "core:unicode/utf8"
import "tzt:disk"
import "tzt:rpc"

// Attachment has a file as two content blocks, of which one is sent.
@(private)
Attachment :: struct {
	label: string,
	needs: Ability, // for whole
	whole: string, // JSON; "": only a link can be sent
	link:  string, // JSON; "": nothing is sent, and label says why
}

// ATTACHED_MAX is how many files go along, and WHOLE_MAX how much of them
// together, as a message has a limit. Of what is beyond there is only a link.
@(private)
ATTACHED_MAX :: 32
@(private)
WHOLE_MAX :: 6 * 1024 * 1024

@(private)
_free_attachments :: proc(list: []Attachment) {
	for file in list {
		delete(file.label)
		delete(file.whole)
		delete(file.link)
	}
	delete(list)
}

@(private)
_read_attachments :: proc(prompt, cwd: string) -> []Attachment {
	files := make([dynamic]Attachment)
	left := WHOLE_MAX
	fence := ""
	rest := prompt
	for line in strings.split_lines_iterator(&rest) {
		text := strings.trim_left_space(line)
		if mark := _fence_of(text); mark != "" {
			switch {
			case fence == "": fence = mark
			case mark[0] == fence[0] && len(mark) >= len(fence) && strings.trim_space(text[len(mark):]) == "": fence = ""
			}
			continue
		}
		if fence != "" do continue
		for {
			path: string
			path, text = _next_picture(text) or_break
			if len(files) == ATTACHED_MAX do return files[:]
			append(&files, _read_attachment(path, cwd, &left))
		}
	}
	return files[:]
}

@(private)
_fence_of :: proc(text: string) -> string {
	FENCE :: 3
	for mark in ([?]string{"`", "~"}) {
		size := len(text) - len(strings.trim_left(text, mark))
		if size >= FENCE do return text[:size]
	}
	return ""
}

// _next_picture returns the path of the first picture in text that is no
// address, and what comes after it.
@(private)
_next_picture :: proc(text: string) -> (path, rest: string, ok: bool) {
	rest = text
	for {
		start := strings.index(rest, "![")
		if start < 0 do return
		rest = rest[start + 2:]
		middle := strings.index(rest, "](")
		if middle < 0 do return
		end := strings.index_byte(rest[middle:], ')')
		if end < 0 do return
		path = strings.trim_space(rest[middle + 2:middle + end])
		rest = rest[middle + end + 1:]
		path = strings.trim_suffix(strings.trim_prefix(path, "<"), ">")
		if path != "" && !strings.contains(path, "://") do return path, rest, true
	}
}

@(private)
_read_attachment :: proc(path, cwd: string, left: ^int) -> (file: Attachment) {
	label := _clone_visible(path, context.temp_allocator)
	full := _own_path(path)
	if !strings.has_prefix(full, "/") do full = fmt.tprintf("%s/%s", strings.trim_suffix(cwd, "/"), full)
	info: posix.stat_t
	if posix.stat(disk.c_path(full), &info) != .OK {
		file.label = fmt.aprintf("%s: %s", label, posix.strerror(posix.errno()))
		return
	}
	file.label = strings.clone(label)
	uri := disk.file_uri(full)
	name := rpc.escape(filepath.base(full))
	is_file := posix.S_ISREG(info.st_mode)
	size := fmt.tprintf(`,"size":%d`, info.st_size) if is_file else ""
	file.link = fmt.aprintf(`{{"type":"resource_link","uri":"%s","name":"%s"%s}}`, uri, name, size)
	if !is_file || int(info.st_size) > left^ do return
	data, err := os.read_entire_file(full, context.temp_allocator)
	if err != nil || len(data) > left^ do return // the agent may have more luck
	kind, type := _kind_of(data, full)
	switch kind {
	case "image", "audio":
		encoded, encode_error := base64.encode(data, allocator = context.temp_allocator)
		if encode_error != nil || len(encoded) > left^ do return
		file.needs = .Image if kind == "image" else .Audio
		at := fmt.tprintf(`,"uri":"%s"`, uri) if kind == "image" else ""
		file.whole = fmt.aprintf(`{{"type":"%s","mimeType":"%s","data":"%s"%s}}`, kind, type, encoded, at)
	case "text":
		file.needs = .Embed
		file.whole = fmt.aprintf(`{{"type":"resource","resource":{{"uri":"%s","text":"%s"}}}}`, uri, rpc.escape(string(data)))
	}
	left^ -= len(file.whole)
	return
}

// _kind_of goes by what is in a file: "image", "audio", "text", or "" for all
// else.
@(private)
_kind_of :: proc(data: []u8, path: string) -> (kind, type: string) {
	text := string(data)
	starts :: strings.has_prefix
	KIND_AT :: 8 // of a RIFF
	switch {
	case starts(text, "\x89PNG\r\n\x1a\n"): type = "image/png"
	case starts(text, "\xff\xd8\xff"): type = "image/jpeg"
	case starts(text, "GIF87a"), starts(text, "GIF89a"): type = "image/gif"
	case starts(text, "ID3"), starts(text, "\xff\xfb"): type = "audio/mpeg"
	case starts(text, "fLaC"): type = "audio/flac"
	case starts(text, "OggS"): type = "audio/ogg"
	case starts(text, "RIFF") && starts(text[min(KIND_AT, len(text)):], "WEBP"): type = "image/webp"
	case starts(text, "RIFF") && starts(text[min(KIND_AT, len(text)):], "WAVE"): type = "audio/wav"
	}
	kind, _, _ = strings.partition(type, "/")
	if type == "" && strings.index_byte(text, 0) < 0 && utf8.valid_string(text) do kind = "text"
	return
}

// _write_attachments adds the blocks to a prompt, and returns what the
// conversation says about them.
@(private)
_write_attachments :: proc(b: ^strings.Builder, files: []Attachment, able: bit_set[Ability]) -> string {
	said := strings.builder_make(context.temp_allocator)
	for file in files {
		how := "sent along"
		switch {
		case file.link == "": how = "not sent along"
		case file.whole != "" && file.needs in able: fmt.sbprintf(b, ",%s", file.whole)
		case:
			how = "sent as a link"
			fmt.sbprintf(b, ",%s", file.link)
		}
		fmt.sbprintf(&said, "[%s: %s]\n", how, file.label)
	}
	return strings.to_string(said)
}
