package headless

// SIGNAL and SESSION_SIZE from a client. A signal goes to the program's
// foreground process group (the holder delivers it, like ^C); a second
// interrupt within SIGINT_THROTTLE_NS of the last is answered and not sent
// (cancel throttle C7). A client sizes only a session no window shows: a
// window leads its size (attach.odin). A lease held by another client
// refuses both (law H3).

import proto "../session_wire"

// SIGNAL_MAX: the highest signal number a client may name.
SIGNAL_MAX :: 64

// SIGINT_THROTTLE_NS: an interrupt this soon after the last is not sent again.
SIGINT_THROTTLE_NS :: i64(400_000_000)

// Signal_Req: deliver signal to session's foreground process group.
Signal_Req :: struct {
	session: u32,
	signal:  i32,
}

@(private)
_signal :: proc(e: ^Engine, s: ^Session, from: Client_Id, m: proto.Signal_Request, now: i64) -> Result {
	if f, refused := _shape_fail(e, s, from).?; refused do return f
	if m.signal < 1 || m.signal > SIGNAL_MAX do return Fail{.Bad_Request, "bad signal number"}
	if m.signal == e.cfg.interrupt_signal {
		if s.last_sigint_ns != 0 && now - s.last_sigint_ns < SIGINT_THROTTLE_NS do return Done{}
		s.last_sigint_ns = now
	}
	append(&e.out, Signal_Req{session = s.term.session_id, signal = m.signal})
	return Done{}
}

@(private)
_size :: proc(e: ^Engine, s: ^Session, from: Client_Id, m: proto.Size_Request) -> Result {
	if f, refused := _shape_fail(e, s, from).?; refused do return f
	if m.size.cols == 0 || m.size.rows == 0 do return Fail{.Bad_Request, "bad size"}
	if attach_shown(s) do return _fail(e, .Busy, "a window shows session %d: resize the pane", s.term.session_id)
	_client_resize(e, s, m.size)
	return Done{}
}

// _shape_fail: why from may not signal or size s, or nil.
@(private = "file")
_shape_fail :: proc(e: ^Engine, s: ^Session, from: Client_Id) -> Maybe(Result) {
	if session_exited(s) do return Result(Fail{.Exited, SESSION_EXITED})
	if lease_blocks(s, from) do return Result(_fail(e, .Busy, "held by %s", lease_owner_name(s)))
	return nil
}
