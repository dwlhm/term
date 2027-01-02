package feature_program_tests

// Programs written to a temp directory and run with files for stdout and
// stderr (and a pipe for stdin when a test types), as `termctl run` would.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import program ".."
import wait "../../../../packages/wait"
import wait_posix "../../../../packages/wait/driver/posix"

Run :: struct {
	code:     int,
	out, err: string, // temp allocator
}

// rig_dir: a fresh directory for one test's files (temp allocator path).
rig_dir :: proc() -> string {
	base := os.get_env("TMPDIR", context.temp_allocator)
	if len(base) == 0 do base = "/tmp"
	tmpl := strings.clone_to_cstring(filepath.join({base, "term-program-XXXXXX"}, context.temp_allocator) or_else "", context.temp_allocator)
	d := posix.mkdtemp(([^]u8)(tmpl))
	return strings.clone_from_cstring(cstring(d), context.temp_allocator)
}

rig_write :: proc(dir, name, source: string) -> string {
	path := filepath.join({dir, name}, context.temp_allocator) or_else name
	_ = os.make_directory_all(filepath.dir(path))
	_ = os.write_entire_file(path, transmute([]u8)source)
	return path
}

rig_opts :: proc(dir: string) -> program.Run_Opts {
	return {cwd = dir, home = dir}
}

// rig_run runs source as <dir>/main.lua with argv; input (when not nil) is
// what stdin holds, then it ends.
rig_run :: proc(source: string, argv: []string = nil, input: Maybe(string) = nil, dir := "") -> Run {
	d := dir if len(dir) > 0 else rig_dir()
	path := rig_write(d, "main.lua", source)
	return rig_run_path(path, argv, input, d)
}

rig_run_path :: proc(path: string, argv: []string, input: Maybe(string), dir: string) -> Run {
	opts := rig_opts(dir)
	out_path, err_path := filepath.join({dir, "stdout"}, context.temp_allocator) or_else "", filepath.join({dir, "stderr"}, context.temp_allocator) or_else ""
	opts.stdout = _open_out(out_path)
	opts.stderr = _open_out(err_path)
	defer wait.stream_close(&opts.stdout)
	defer wait.stream_close(&opts.stderr)
	if s, has := input.?; has {
		p: [2]posix.FD
		_ = posix.pipe(&p)
		_ = posix.write(p[1], raw_data(s), len(s))
		posix.close(p[1])
		opts.stdin = wait_posix.fd_stream(p[0], owned = true)
	}
	defer wait.stream_close(&opts.stdin)
	code := program.program_run(path, argv, opts)
	out, _ := os.read_entire_file(out_path, context.temp_allocator)
	err, _ := os.read_entire_file(err_path, context.temp_allocator)
	return {code, string(out), string(err)}
}

@(private)
_open_out :: proc(path: string) -> wait.Stream {
	fd := posix.open(strings.clone_to_cstring(path, context.temp_allocator), {.WRONLY, .CREAT, .TRUNC}, {.IRUSR, .IWUSR})
	return wait_posix.fd_stream(fd, owned = true)
}

// rig_describe: a Run's text for a failing expectation.
rig_describe :: proc(r: Run) -> string {
	return fmt.tprintf("code %d, stdout %q, stderr %q", r.code, r.out, r.err)
}
