package session_wire

// Encoders/decoders for the structs in msg.odin. enc_* append to a
// Wire_Writer; dec_* read from a Wire_Reader and leave validity in r.ok.

import codec "../ipc/codec"

// dec_count reads a count and rejects one the rest of the payload cannot hold
// (each item takes at least min_size bytes), so a hostile count never allocates.
@(private)
dec_count :: proc(r: ^codec.Wire_Reader, min_size: int) -> int {
	n := int(codec.wr_u32(r))
	if !r.ok || n * min_size > len(r.buf) - r.off {
		r.ok = false
		return 0
	}
	return n
}

enc_hello ::proc(w: ^codec.Wire_Writer, m: Hello_Msg) {
	codec.ww_u32(w, m.version)
	codec.ww_u8(w, u8(m.role))
	codec.ww_u64(w, m.caps)
	codec.ww_str(w, m.build)
}

dec_hello :: proc(r: ^codec.Wire_Reader) -> (m: Hello_Msg) {
	m.version = codec.wr_u32(r)
	role := codec.wr_u8(r)
	if role < u8(Stream_Role.Core) || role > u8(Stream_Role.Derived) do r.ok = false
	m.role = Stream_Role(role)
	m.caps = codec.wr_u64(r)
	m.build = codec.wr_str(r)
	return
}

enc_size :: proc(w: ^codec.Wire_Writer, m: Size_Msg) {
	codec.ww_u16(w, m.cols); codec.ww_u16(w, m.rows); codec.ww_u16(w, m.xpixel); codec.ww_u16(w, m.ypixel)
}

dec_size :: proc(r: ^codec.Wire_Reader) -> (m: Size_Msg) {
	m.cols, m.rows, m.xpixel, m.ypixel = codec.wr_u16(r), codec.wr_u16(r), codec.wr_u16(r), codec.wr_u16(r)
	return
}

enc_spawn :: proc(w: ^codec.Wire_Writer, m: ^Spawn_Msg) {
	codec.ww_str(w, m.name)
	codec.ww_u32(w, u32(m.argc))
	for s in m.argv[:m.argc] do codec.ww_str(w, s)
	codec.ww_u32(w, u32(m.envc))
	for s in m.env[:m.envc] do codec.ww_str(w, s)
	codec.ww_str(w, m.cwd)
	enc_size(w, m.size)
}

dec_spawn :: proc(r: ^codec.Wire_Reader, m: ^Spawn_Msg) {
	m^ = {}
	m.name = codec.wr_str(r)
	m.argc = int(codec.wr_u32(r))
	if m.argc < 1 || m.argc > STREAM_MAX_ARGV {
		r.ok = false
		return
	}
	for i in 0..<m.argc do m.argv[i] = codec.wr_str(r)
	m.envc = int(codec.wr_u32(r))
	if m.envc > STREAM_MAX_ENV {
		r.ok = false
		return
	}
	for i in 0..<m.envc do m.env[i] = codec.wr_str(r)
	m.cwd = codec.wr_str(r)
	m.size = dec_size(r)
	if m.cols == 0 || m.rows == 0 do r.ok = false
}

enc_exit :: proc(w: ^codec.Wire_Writer, m: Exit_Msg) {
	codec.ww_i32(w, m.code); codec.ww_i32(w, m.signal); codec.ww_bool(w, m.signaled)
}

dec_exit :: proc(r: ^codec.Wire_Reader) -> (m: Exit_Msg) {
	m.code, m.signal, m.signaled = codec.wr_i32(r), codec.wr_i32(r), codec.wr_bool(r)
	return
}

enc_proc_info :: proc(w: ^codec.Wire_Writer, m: Proc_Info_Msg) {
	codec.ww_i32(w, m.pgid); codec.ww_str(w, m.name); codec.ww_str(w, m.cwd)
}

dec_proc_info :: proc(r: ^codec.Wire_Reader) -> (m: Proc_Info_Msg) {
	m.pgid, m.name, m.cwd = codec.wr_i32(r), codec.wr_str(r), codec.wr_str(r)
	return
}

enc_welcome :: proc(w: ^codec.Wire_Writer, m: Welcome_Msg) {
	codec.ww_u32(w, m.version); codec.ww_u64(w, m.instance); codec.ww_u32(w, m.pid)
	codec.ww_str(w, m.build); codec.ww_u8(w, m.previous); codec.ww_u32(w, m.crashes); codec.ww_u32(w, m.count)
}

dec_welcome :: proc(r: ^codec.Wire_Reader) -> (m: Welcome_Msg) {
	m.version, m.instance, m.pid = codec.wr_u32(r), codec.wr_u64(r), codec.wr_u32(r)
	m.build, m.previous, m.crashes, m.count = codec.wr_str(r), codec.wr_u8(r), codec.wr_u32(r), codec.wr_u32(r)
	return
}

enc_held :: proc(w: ^codec.Wire_Writer, m: Held_Session) {
	codec.ww_u32(w, m.id); codec.ww_u32(w, m.pid); codec.ww_u64(w, u64(m.started_unix)); enc_size(w, m.size)
	codec.ww_bool(w, m.exited); enc_exit(w, m.exit)
}

dec_held :: proc(r: ^codec.Wire_Reader) -> (m: Held_Session) {
	m.id, m.pid, m.started_unix, m.size = codec.wr_u32(r), codec.wr_u32(r), i64(codec.wr_u64(r)), dec_size(r)
	m.exited, m.exit = codec.wr_bool(r), dec_exit(r)
	return
}

// Theme: the colours a viewer draws where a program set none (V_THEME), sRGB.
Theme :: struct {
	foreground: [3]u8,
	background: [3]u8,
	cursor:     [3]u8,
	palette:    [THEME_ANSI_COLORS][3]u8, // the 16 ANSI colours
}

THEME_ANSI_COLORS :: 16

// THEME_BYTES: a V_THEME body, 3 × u8 fg · 3 × u8 bg · 3 × u8 cursor ·
// 16 × 3 × u8 palette; a newer viewer may append fields, read past.
THEME_BYTES :: size_of(Theme)

enc_theme :: proc(w: ^codec.Wire_Writer, m: Theme) {
	for c in ([3][3]u8{m.foreground, m.background, m.cursor}) do for b in c do codec.ww_u8(w, b)
	for c in m.palette do for b in c do codec.ww_u8(w, b)
}

// dec_theme reads a V_THEME body; ok = false when it is too short.
dec_theme :: proc(r: ^codec.Wire_Reader) -> (m: Theme, ok: bool) {
	for &b in m.foreground do b = codec.wr_u8(r)
	for &b in m.background do b = codec.wr_u8(r)
	for &b in m.cursor do b = codec.wr_u8(r)
	for &c in m.palette do for &b in c do b = codec.wr_u8(r)
	return m, r.ok
}

enc_attach :: proc(w: ^codec.Wire_Writer, m: Attach_Msg) {
	codec.ww_u32(w, m.id); enc_size(w, m.size); codec.ww_bool(w, m.observe)
	codec.ww_u64(w, m.caps)
	codec.ww_u64(w, m.budget_min)
	codec.ww_u64(w, m.budget_max)
	codec.ww_u32(w, m.model)
}

dec_attach :: proc(r: ^codec.Wire_Reader) -> (m: Attach_Msg) {
	m.id, m.size, m.observe, m.caps = codec.wr_u32(r), dec_size(r), codec.wr_bool(r), codec.wr_u64(r)
	if r.ok && r.off < len(r.buf) do m.budget_min, m.budget_max = codec.wr_u64(r), codec.wr_u64(r)
	if r.ok && r.off < len(r.buf) do m.model = codec.wr_u32(r)
	return
}


enc_row :: proc(w: ^codec.Wire_Writer, m: Session_Row) {
	codec.ww_u32(w, m.id); codec.ww_u8(w, u8(m.state)); codec.ww_u8(w, u8(m.source))
	codec.ww_bool(w, m.suspect); codec.ww_bool(w, m.active)
	codec.ww_bool(w, m.attached); codec.ww_u32(w, m.pid); codec.ww_u32(w, m.elapsed_s)
	codec.ww_u32(w, m.quiet_s); codec.ww_i32(w, m.exit_code)
	codec.ww_u16(w, m.cols); codec.ww_u16(w, m.rows)
	codec.ww_u32(w, m.cmd_seq); codec.ww_i32(w, m.last_cmd_exit); codec.ww_bool(w, m.has_cmd_exit)
	codec.ww_u32(w, m.finish_seq); codec.ww_u8(w, u8(m.finish_status))
	codec.ww_bool(w, m.has_finish_code); codec.ww_i32(w, m.finish_code)
	codec.ww_str(w, m.name)
	codec.ww_str(w, m.process); codec.ww_str(w, m.command)
	codec.ww_str(w, m.cwd); codec.ww_str(w, m.title)
	codec.ww_str(w, m.status); codec.ww_str(w, m.controller)
	codec.ww_bool(w, m.controller_pass)
	codec.ww_str(w, m.app); codec.ww_str(w, m.kind)
	codec.ww_bool(w, m.working)
}

dec_row :: proc(r: ^codec.Wire_Reader) -> (m: Session_Row) {
	m.id = codec.wr_u32(r)
	state := codec.wr_u8(r)
	if state < u8(Session_State.Prompt) || state > u8(Session_State.Idle) do r.ok = false
	m.state = Session_State(state)
	src := codec.wr_u8(r)
	if src < u8(State_Source.Pgrp) || src > u8(State_Source.Exit) do r.ok = false
	m.source = State_Source(src)
	m.suspect, m.active, m.attached = codec.wr_bool(r), codec.wr_bool(r), codec.wr_bool(r)
	m.pid, m.elapsed_s = codec.wr_u32(r), codec.wr_u32(r)
	m.quiet_s, m.exit_code = codec.wr_u32(r), codec.wr_i32(r)
	m.cols, m.rows = codec.wr_u16(r), codec.wr_u16(r)
	m.cmd_seq, m.last_cmd_exit, m.has_cmd_exit = codec.wr_u32(r), codec.wr_i32(r), codec.wr_bool(r)
	m.finish_seq = codec.wr_u32(r)
	fst := codec.wr_u8(r)
	if fst > u8(Finish_Status.Error) do r.ok = false
	m.finish_status = Finish_Status(fst)
	m.has_finish_code, m.finish_code = codec.wr_bool(r), codec.wr_i32(r)
	m.name, m.process, m.command = codec.wr_str(r), codec.wr_str(r), codec.wr_str(r)
	m.cwd = codec.wr_str(r)
	m.title, m.status, m.controller = codec.wr_str(r), codec.wr_str(r), codec.wr_str(r)
	m.controller_pass = codec.wr_bool(r)
	m.app, m.kind = codec.wr_str(r), codec.wr_str(r)
	m.working = codec.wr_bool(r)
	return
}

enc_finish_event :: proc(w: ^codec.Wire_Writer, m: Finish_Event) {
	codec.ww_u32(w, m.id); codec.ww_u32(w, m.seq)
	codec.ww_bool(w, m.has_code); codec.ww_i32(w, m.exit_code)
	codec.ww_u8(w, u8(m.status))
}

dec_finish_event :: proc(r: ^codec.Wire_Reader) -> (m: Finish_Event) {
	m.id, m.seq = codec.wr_u32(r), codec.wr_u32(r)
	m.has_code, m.exit_code = codec.wr_bool(r), codec.wr_i32(r)
	st := codec.wr_u8(r)
	if st != u8(Finish_Status.Ok) && st != u8(Finish_Status.Error) do r.ok = false
	m.status = Finish_Status(st)
	return
}

enc_observe_result :: proc(w: ^codec.Wire_Writer, m: Observe_Result) {
	enc_row(w, m.row)
	codec.ww_u16(w, m.cols); codec.ww_u16(w, m.rows)
	codec.ww_bool(w, m.is_alt)
	codec.ww_u8(w, u8(m.prompt_state))
	codec.ww_bool(w, m.has_cmd_exit)
	codec.ww_i32(w, m.cmd_exit_code)
	codec.ww_u32(w, m.cmd_seq)
	codec.ww_str(w, m.text)
}

dec_observe_result :: proc(r: ^codec.Wire_Reader) -> (m: Observe_Result) {
	m.row = dec_row(r)
	m.cols, m.rows = codec.wr_u16(r), codec.wr_u16(r)
	m.is_alt = codec.wr_bool(r)
	ps := codec.wr_u8(r)
	if ps > u8(Prompt_State.Executing) do r.ok = false
	m.prompt_state = Prompt_State(ps)
	m.has_cmd_exit = codec.wr_bool(r)
	m.cmd_exit_code = codec.wr_i32(r)
	m.cmd_seq = codec.wr_u32(r)
	m.text = codec.wr_str(r)
	return
}

enc_watch_req :: proc(w: ^codec.Wire_Writer, m: Watch_Request) {
	codec.ww_u32(w, m.id)
	codec.ww_u8(w, transmute(u8)m.events)
	codec.ww_u32(w, m.timeout_ms)
	codec.ww_bool(w, m.has_since)
	codec.ww_u32(w, m.since)
}

dec_watch_req :: proc(r: ^codec.Wire_Reader) -> (m: Watch_Request) {
	m.id = codec.wr_u32(r)
	events := codec.wr_u8(r)
	known := transmute(u8)WATCH_EVENTS
	if events & ~known != 0 do r.ok = false
	m.events = transmute(Watch_Event_Flags)events
	m.timeout_ms = codec.wr_u32(r)
	m.has_since = codec.wr_bool(r)
	m.since = codec.wr_u32(r)
	return
}

enc_watch_result :: proc(w: ^codec.Wire_Writer, m: Watch_Result) {
	codec.ww_u32(w, m.id)
	codec.ww_u8(w, u8(m.event))
	codec.ww_i32(w, m.exit_code)
	codec.ww_u8(w, u8(m.prompt_state))
	codec.ww_u32(w, m.cmd_seq)
}

dec_watch_result :: proc(r: ^codec.Wire_Reader) -> (m: Watch_Result) {
	m.id = codec.wr_u32(r)
	ev := codec.wr_u8(r)
	if ev > u8(max(Watch_Event)) do r.ok = false
	m.event = Watch_Event(ev)
	m.exit_code = codec.wr_i32(r)
	ps := codec.wr_u8(r)
	if ps > u8(Prompt_State.Executing) do r.ok = false
	m.prompt_state = Prompt_State(ps)
	m.cmd_seq = codec.wr_u32(r)
	return
}
