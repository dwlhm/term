package feature_program

// Native ops on time, text and the program's own terminal.

import "core:c"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"
import pty "../../../packages/pty"
import wait "../../../packages/wait"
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
		if !pty.tty_raw_enter(pg.tty_dev, &pg.tty) do return 0, "raw: the program's input is not a terminal"
	} else {
		pty.tty_raw_exit(pg.tty_dev, &pg.tty)
	}
	pg.raw = on
	return 0, ""
}

op_size :: proc(pg: ^Program, L: ^lua.State) -> (c.int, string) {
	cols, rows, _, _, ok := pty.tty_size(pg.tty_dev)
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
		n, eof, wb, err := wait.stream_read(pg.opts.stdin, buf[:])
		switch {
		case n > 0: ops_finish(pg, i, string(buf[:n]))
		case eof:   ops_finish(pg, i)
		case err != .None:
			ops_fail(pg, i, "failed", strings.concatenate({"input: ", _stream_err_text(err)}, context.temp_allocator))
		case wb:
		}
		return
	}
}

@(private = "file")
_stream_err_text :: proc(err: wait.Error) -> string {
	switch err {
	case .Closed:      return "stream closed"
	case .Unsupported: return "unsupported"
	case .Busy:        return "would block"
	case .System:
		ebuf: [128]u8
		if msg := wait.last_os_error_text(ebuf[:]); len(msg) > 0 {
			return strings.clone(msg, context.temp_allocator)
		}
		return "io error"
	case .None, .Bad_Opts:
		return "io error"
	}
	return "io error"
}

@(private = "file")
_write_line :: proc(s: wait.Stream, text: string) -> string {
	if err := write_all(s, transmute([]u8)text); len(err) > 0 do return err
	return write_all(s, {'\n'})
}

// write_all writes every byte (a closed pipe is an error, not a signal).
write_all :: proc(s: wait.Stream, b: []u8) -> string {
	if err := wait.stream_write_all(s, b); err != .None {
		return strings.concatenate({"write: ", _stream_err_text(err)}, context.temp_allocator)
	}
	return ""
}
