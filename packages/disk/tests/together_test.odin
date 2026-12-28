package disk_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import "tzt:disk"
import "tzt:testkit"

// Each write takes the metadata of a file that the others replace meanwhile.
@(test)
atomic_writes_at_once_all_succeed :: proc(t: ^testing.T) {
	Writer :: struct {
		path:    string,
		problem: string, // the first one
	}
	dir := testkit.scratch(t, "disk-together")
	defer testkit.discard(dir)
	path := fmt.tprintf("%s/f", dir)
	writers: [6]Writer
	threads: [6]^thread.Thread
	for &w, i in writers {
		w.path = path
		threads[i] = thread.create_and_start_with_poly_data(&w, proc(w: ^Writer) {
			for _ in 0 ..< 100 {
				problem := disk.atomic_write(w.path, transmute([]u8)string("whole\n"), "test")
				if w.problem == "" do w.problem = problem
				else do delete(problem)
			}
		}, context)
	}
	for running in threads do thread.destroy(running)
	for w in writers {
		testing.expect_value(t, w.problem, "")
		delete(w.problem)
	}
	testing.expect_value(t, testkit.content(dir, "f"), "whole\n")
	names, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	testing.expect(t, err == nil && len(names) == 1, "a temporary file is left")
	testing.expect(t, strings.has_suffix(names[0].name, "f"))
}
