package disk_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "tzt:disk"
import "tzt:testkit"

@(test)
atomic_write_preserves_permissions :: proc(t: ^testing.T) {
	dir := testkit.scratch(t, "disk-perm")
	defer testkit.discard(dir)

	cases := []struct {
		name: string,
		mode: posix.mode_t,
	}{
		{"script.sh", {.IRUSR, .IWUSR, .IXUSR, .IRGRP, .IXGRP, .IROTH, .IXOTH}}, // 0755
		{"secret.key", {.IRUSR, .IWUSR}},                                        // 0600
	}

	for c in cases {
		path := fmt.tprintf("%s/%s", dir, c.name)
		testkit.write(t, dir, c.name, "old\n")
		testing.expect(t, posix.chmod(disk.c_path(path), c.mode) == .OK)

		err := disk.atomic_write(path, transmute([]u8)string("new\n"), "test")
		defer delete(err)
		testing.expect_value(t, err, "")

		info, ok := disk.look(path)
		testing.expect(t, ok)
		got_mode := info.st_mode & {.IRUSR, .IWUSR, .IXUSR, .IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH}
		testing.expect_value(t, got_mode, c.mode)

		data, rerr := os.read_entire_file(path, context.temp_allocator)
		testing.expect(t, rerr == nil)
		testing.expect_value(t, string(data), "new\n")
	}
}

@(test)
run_command_survives_closed_stdin_sigpipe :: proc(t: ^testing.T) {
	// 512 KB payload to a child that exits immediately without reading stdin.
	big := strings.repeat("x", 512 * 1024, context.temp_allocator)
	res := disk.run_command({"/usr/bin/true"}, "", big)
	defer disk.free_process_result(&res)
	testing.expect(t, res.ok)
	testing.expect_value(t, res.exit_code, 0)
}

@(test)
run_command_large_stdin_to_stdout_does_not_deadlock :: proc(t: ^testing.T) {
	// 1 MB echoed back through stdout while stdin is still being written.
	big := strings.repeat("0123456789abcdef", 64 * 1024, context.temp_allocator)
	res := disk.run_command({"/bin/cat"}, "", big)
	defer disk.free_process_result(&res)
	testing.expect(t, res.ok)
	testing.expect_value(t, res.exit_code, 0)
	testing.expect_value(t, len(res.stdout), len(big))
	testing.expect_value(t, string(res.stdout), big)
}

@(test)
run_command_large_stderr_before_stdout_eof_does_not_deadlock :: proc(t: ^testing.T) {
	// Writes 300 KB to stderr and then prints "done" to stdout.
	res := disk.run_command({"/bin/sh", "-c", "dd if=/dev/zero bs=1024 count=300 2>/dev/null | tr '\\0' 'e' >&2; printf done"})
	defer disk.free_process_result(&res)
	testing.expect(t, res.ok)
	testing.expect_value(t, res.exit_code, 0)
	testing.expect_value(t, len(res.stderr), 300 * 1024)
	testing.expect_value(t, string(res.stdout), "done")
}
