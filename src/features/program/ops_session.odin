package feature_program

// Native ops on sessions: each one is a request to the session core (its
// answer ends the op) — sessions, session_open, session_kill, snapshot,
// settle, act (ops_act.odin), lease, release, lease_mode — and lease_events,
// a stream of what happens to a lease the program holds.

import "core:fmt"
import "core:time"
import proto "../../../packages/session_wire"
import rt "../session_runtime"
import lua "../../platform/lua"
import codec "../../../packages/ipc/codec"

SESSION_SIZE_DEFAULT :: proto.Size_Msg{cols = 120, rows = 36}

op_start_sessions :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) {
	return core_start(pg, proto.MSG_LIST, nil, push_rows)
}

// op_start_session_open: {argv, cwd, name, env, clean_env, cols, rows}; no
// argv = the user's login shell. A core is started when none runs.
op_start_session_open :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) {
	if lua.type(L, 2) != .Table do return {}, "session_open takes {argv, cwd, name, env, clean_env, cols, rows}"
	spec: proto.Spawn_Msg
	argv, env := field_list(L, 2, "argv"), field_list(L, 2, "env")
	if len(argv) > proto.STREAM_MAX_ARGV do return {}, fmt.tprintf("session_open: argv has over %d words", proto.STREAM_MAX_ARGV)
	clean := field_bool(L, 2, "clean_env")
	if len(env) + int(clean) > proto.STREAM_MAX_ENV do return {}, fmt.tprintf("session_open: env has over %d entries", proto.STREAM_MAX_ENV)
	for a, i in argv do spec.argv[i] = a
	spec.argc = len(argv)
	if spec.argc == 0 {
		spec.argv[0], spec.argv[1], spec.argc = pg.opts.shell, "-l", 2
	}
	for e, i in env do spec.env[i] = e
	spec.envc = len(env)
	if clean {
		spec.env[spec.envc] = rt.SESSION_ENV_CLEAN
		spec.envc += 1
	}
	spec.name = field_str(L, 2, "name")
	spec.cwd = field_str(L, 2, "cwd")
	spec.cwd = program_path(pg, spec.cwd) if len(spec.cwd) > 0 else pg.opts.cwd
	cols, rows := field_num(L, 2, "cols", f64(SESSION_SIZE_DEFAULT.cols)), field_num(L, 2, "rows", f64(SESSION_SIZE_DEFAULT.rows))
	if cols < 2 || cols > 1000 || rows < 1 || rows > 500 do return {}, "session_open: cols 2–1000, rows 1–500"
	spec.size = {cols = u16(cols), rows = u16(rows)}
	buf := make([]u8, 64 * 1024, context.temp_allocator)
	w := codec.wire_writer(buf)
	proto.enc_spawn(&w, &spec)
	if !w.ok do return {}, "session_open: the command and environment are too large"
	return core_start(pg, proto.MSG_CREATE, codec.wire_bytes_written(&w), push_u32, start = true)
}

op_start_session_kill :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) {
	id := session_arg(L) or_else 0
	if id == 0 do return {}, "session_close takes a session"
	b: [4]u8
	w := codec.wire_writer(b[:])
	codec.ww_u32(&w, id)
	return core_start(pg, proto.MSG_KILL, codec.wire_bytes_written(&w), push_true)
}

// op_start_snapshot: {id, history = lines of scrollback}.
op_start_snapshot :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) {
	id := session_arg(L) or_else 0
	if id == 0 do return {}, "snapshot takes a session"
	history := field_num(L, 2, "history") if lua.type(L, 2) == .Table else 0
	b: [16]u8
	w := codec.wire_writer(b[:])
	proto.enc_snapshot_req(&w, {id = id, history = u32(clamp(history, 0, 100_000)), since = -1})
	return core_start(pg, proto.MSG_SNAPSHOT, codec.wire_bytes_written(&w), push_snapshot)
}

// op_start_settle: {id, since = gen, quiet = s, timeout = s}: the screen
// moved past since and stayed quiet for quiet ({settled = true, gen, …}),
// or timeout passed ({settled = false}).
op_start_settle :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) {
	id := session_arg(L) or_else 0
	if id == 0 do return {}, "wait takes a session"
	since := field_num(L, 2, "since")
	quiet, timeout := field_num(L, 2, "quiet", 0.05), field_num(L, 2, "timeout", 10)
	if quiet < 0 || timeout < 0 || since < 0 do return {}, "wait: since, quiet and timeout are ≥ 0"
	b: [24]u8
	w := codec.wire_writer(b[:])
	proto.enc_settle_req(&w, {id = id, since = u64(since), quiet_ms = _ms(quiet), timeout_ms = max(_ms(timeout), 1)})
	op, err := core_start(pg, proto.MSG_SETTLE, codec.wire_bytes_written(&w), push_settle)
	op.timed_out = push_unsettled // a screen that did not move or go quiet in time is an answer
	return op, err
}

// op_start_lease: {id, owner}: the session's input is the program's until it
// releases it (or a person takes it back, the program ends or the link goes).
op_start_lease :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) {
	id := session_arg(L) or_else 0
	if id == 0 do return {}, "lease takes a session"
	owner := field_str(L, 2, "owner")
	b: [128]u8
	w := codec.wire_writer(b[:])
	proto.enc_lease_req(&w, {id, owner[:min(len(owner), proto.LEASE_OWNER_MAX)]})
	return core_start(pg, proto.MSG_LEASE, codec.wire_bytes_written(&w), push_true)
}

// op_start_release: {id, flush}: flush = the input a person typed meanwhile
// reaches the program.
op_start_release :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) {
	return _lease_flag(pg, L, proto.MSG_LEASE_RELEASE, "flush")
}

// op_start_lease_mode: {id, pass}: pass = a person's typing goes through.
op_start_lease_mode :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) {
	return _lease_flag(pg, L, proto.MSG_LEASE_MODE, "pass")
}

// op_start_lease_events: a stream of {kind = human|takeover|exited|removed,
// …} for the session's lease, until it is cancelled or the link goes.
op_start_lease_events :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) {
	id := session_arg(L) or_else 0
	if id == 0 do return {}, "lease_events takes a session"
	if !pg.core_open do return {}, "lease_events: the program holds no lease"
	return Op{kind = .Lease_Events, session = id}, ""
}

_lease_flag :: proc(pg: ^Program, L: ^lua.State, kind: u8, flag: cstring) -> (Op, string) {
	id := session_arg(L) or_else 0
	if id == 0 do return {}, "a lease op takes a session"
	b: [8]u8
	w := codec.wire_writer(b[:])
	proto.enc_lease_flag(&w, {id, field_bool(L, 2, flag)})
	return core_start(pg, kind, codec.wire_bytes_written(&w), push_true)
}

// _ms: seconds as milliseconds on the wire.
@(private)
_ms :: proc(s: f64) -> u32 { return u32(clamp(s * f64(time.Second / time.Millisecond), 0, f64(max(u32)))) }
