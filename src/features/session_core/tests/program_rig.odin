package feature_session_core_tests

// Term programs (features/program) run against the tiers: the source is
// written to a directory of its own (not the session dir: the core removes
// that), stdout and stderr go to files there, and the results are kept with
// the test's allocator (a run may happen in another thread).

import "base:runtime"
import "core:os"
import "core:strings"
import "core:sys/posix"
import program "../../program"
import wait "../../../../packages/wait"
import wait_posix "../../../../packages/wait/driver/posix"

Prog_Run :: struct {
	path, dir: string,
	code:      int,
	out, err:  string,
	alloc:     runtime.Allocator, // the test's: a run in another thread still frees right
}

// prog_run runs source with stdout and stderr in files of its own dir.
prog_run :: proc(r: ^Prog_Run) {
	open :: proc(path: string) -> wait.Stream {
		fd := posix.open(strings.clone_to_cstring(path, context.temp_allocator), {.WRONLY, .CREAT, .TRUNC}, {.IRUSR, .IWUSR})
		return wait_posix.fd_stream(fd, owned = true)
	}
	out, err := strings.concatenate({r.dir, "/out"}, context.temp_allocator), strings.concatenate({r.dir, "/err"}, context.temp_allocator)
	opts := program.Run_Opts{stdout = open(out), stderr = open(err), cwd = r.dir, home = r.dir, shell = "/bin/sh"}
	defer wait.stream_close(&opts.stdout)
	defer wait.stream_close(&opts.stderr)
	r.code = program.program_run(r.path, nil, opts)
	o, _ := os.read_entire_file(out, r.alloc)
	e, _ := os.read_entire_file(err, r.alloc)
	r.out, r.err = string(o), string(e)
}

prog_make :: proc(t: ^Tiers, source: string) -> ^Prog_Run {
	r := new(Prog_Run)
	r.alloc = context.allocator
	tmpl := strings.clone_to_cstring("/tmp/tsp-XXXXXX", context.temp_allocator) // not the session dir: the core removes that
	r.dir = strings.clone_from_cstring(cstring(posix.mkdtemp(([^]u8)(tmpl))))
	r.path = strings.concatenate({r.dir, "/main.lua"})
	_ = os.write_entire_file(r.path, transmute([]u8)source)
	return r
}

prog_free :: proc(r: ^Prog_Run) {
	_ = os.remove_all(r.dir)
	delete(r.path); delete(r.dir); delete(r.out); delete(r.err)
	free(r)
}
