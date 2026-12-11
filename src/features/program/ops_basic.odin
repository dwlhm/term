package feature_program

// Native ops on time, text and the program's own terminal.

import "core:c"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import "core:time"
import pty "../../../packages/pty"
import lua "../../platform/lua"

READ_FILE_MAX :: 16 * 1024 * 1024
INPUT_CHUNK :: 4096

op_now :: proc(pg: ^Program, L: ^lua.State) -> (c.int, string) {
	lua.pushnumber(L, lua.Number(f64(time.to_unix_nanoseconds(time.now())) / 1e9))
	return 1, ""
}

op_print :: proc(pg: ^Program, L: ^lua.State) -> (c.int, string) {
	return 0, _write_line(pg.opts.stdout, lua.tostring(L, 2))
}

op_log :: proc(pg: ^Program, L: ^lua.State) -> (c.int, string) {
	return 0, _write_line(pg.opts.stderr, lua.tostring(L, 2))
}

op_out :: proc(pg: ^Program, L: ^lua.State) -> (c.int, string) {
	return 0, write_all(pg.opts.stdout, transmute([]u8)lua.tostring(L, 2))
}

// op_raw puts the program's terminal in raw mode (or back); it is put back
// when the program ends, however it ends.
op_raw :: proc(pg: ^Program, L: ^lua.State) -> (c.int, string) {
	on := lua.toboolean(L, 2) != 0
	if on == pg.raw do return 0, ""
	if on {
		if !pty.tty_raw_enter(pg.opts.stdin, &pg.tty) do return 0, "raw: the program's input is not a terminal"
	} else {
		pty.tty_raw_exit(pg.opts.stdin, &pg.tty)
	}
	pg.raw = on
	return 0, ""
}

op_size :: proc(pg: ^Program, L: ^lua.State) -> (c.int, string) {
	cols, rows, _, _, ok := pty.tty_size(pg.opts.stdout)
	if !ok do return 0, "size: the program's output is not a terminal"
	lua.createtable(L, 0, 2)
	lua.pushinteger(L, lua.Integer(cols))
	lua.setfield(L, -2, "cols")
	lua.pushinteger(L, lua.Integer(rows))
	lua.setfield(L, -2, "rows")
	return 1, ""
}

// op_read_file: a relative path is from the program's working directory,
// ~/ from home.
op_read_file :: proc(pg: ^Program, L: ^lua.State) -> (c.int, string) {
	path := program_path(pg, lua.tostring(L, 2))
	info, serr := os.stat(path, context.temp_allocator)
	if serr != nil do return 0, strings.concatenate({"read_file: ", path, ": ", os.error_string(serr)}, context.temp_allocator)
	if info.size > READ_FILE_MAX do return 0, strings.concatenate({"read_file: ", path, " is over 16 MiB"}, context.temp_allocator)
	data, rerr := os.read_entire_file(path, context.temp_allocator)
	if rerr != nil do return 0, strings.concatenate({"read_file: ", path, ": ", os.error_string(rerr)}, context.temp_allocator)
	lua.pushstring(L, string(data))
	return 1, ""
}

// program_path resolves a path the program gave (temp allocator).
program_path :: proc(pg: ^Program, p: string) -> string {
	if strings.has_prefix(p, "~/") do return filepath.join({pg.opts.home, p[2:]}, context.temp_allocator) or_else p
	if filepath.is_abs(p) do return p
	return filepath.join({pg.opts.cwd, p}, context.temp_allocator) or_else p
}

op_start_timer :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) {
	s := f64(lua.tonumberx(L, 2, nil))
	if !(s >= 0) do return {}, "timer takes seconds ≥ 0"
	return Op{kind = .Timer, deadline = time.tick_add(time.tick_now(), time.Duration(s * f64(time.Second)))}, ""
}

// op_start_input: what is typed next; a timeout < 0 waits for ever.
op_start_input :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) {
	s := f64(lua.tonumberx(L, 2, nil))
	op := Op{kind = .Input}
	if s >= 0 do op.deadline = time.tick_add(time.tick_now(), time.Duration(s * f64(time.Second)))
	return op, ""
}

// ops_read_input ends the first input op with what stdin has (nil: it ended).
ops_read_input :: proc(pg: ^Program) {
	for op, i in pg.ops {
		if op.kind != .Input do continue
		buf: [INPUT_CHUNK]u8
		n := posix.read(pg.opts.stdin, raw_data(buf[:]), len(buf))
		switch {
		case n > 0: ops_finish(pg, i, string(buf[:n]))
		case n == 0: ops_finish(pg, i)
		case posix.errno() != .EINTR && posix.errno() != .EAGAIN:
			ops_fail(pg, i, "failed", strings.concatenate({"input: ", string(posix.strerror(posix.errno()))}, context.temp_allocator))
		}
		return
	}
}

@(private = "file")
_write_line :: proc(fd: posix.FD, s: string) -> string {
	if err := write_all(fd, transmute([]u8)s); len(err) > 0 do return err
	return write_all(fd, {'\n'})
}

// write_all writes every byte (a closed pipe is an error, not a signal).
write_all :: proc(fd: posix.FD, b: []u8) -> string {
	rest := b
	for len(rest) > 0 {
		n := posix.write(fd, raw_data(rest), len(rest))
		if n < 0 {
			if posix.errno() == .EINTR do continue
			return strings.concatenate({"write: ", string(posix.strerror(posix.errno()))}, context.temp_allocator)
		}
		rest = rest[n:]
	}
	return ""
}
