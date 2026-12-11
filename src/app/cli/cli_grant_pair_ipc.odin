package cli

// Production transport for `termd grant pair`: one ipc.Client holds the
// START request until the core sends MSG_PAIR_CODE, then CONFIRM completes the
// pairing. Tests inject Pair_Io directly and never open a socket.

import "core:sys/posix"
import "core:time"
import proto "../../../packages/session_wire"
import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"

Pair_Ipc :: struct {
	c:       plat_ipc.Client,
	ticket:  plat_ipc.Ticket,
	started: bool,
	open:    bool,
}

pair_ipc_io :: proc() -> Pair_Io {
	p := new(Pair_Ipc)
	return {
		data = p,
		start = _pair_ipc_start,
		confirm = _pair_ipc_confirm,
		ask = _pair_ipc_ask,
		close = _pair_ipc_close,
	}
}

@(private = "file")
_pair_ipc_start :: proc(data: rawptr, session: u32, name: string) -> ([6]u8, Pair_Error) {
	p := (^Pair_Ipc)(data)
	if err := rt.session_open(&p.c, .Cli, false); err.kind != .None do return {}, _pair_ipc_error(err)
	p.open = true
	buf: [proto.PAIR_NAME_MAX + 16]u8
	w := codec.wire_writer(buf[:])
	proto.enc_pair_start_req(&w, {session = session, name = name})
	ticket, err := plat_ipc.client_start(&p.c, proto.MSG_PAIR_START, codec.wire_bytes_written(&w))
	if err.kind != .None do return {}, _pair_ipc_error(err)
	p.ticket, p.started = ticket, true

	deadline := time.tick_now()._nsec + i64(PAIR_TIMEOUT_MS) * 1_000_000
	for {
		left := deadline - time.tick_now()._nsec
		if left <= 0 do return {}, .Timeout
		ev, perr := plat_ipc.client_poll(&p.c, time.Duration(left))
		if perr.kind == .Timeout do continue
		if perr.kind != .None do return {}, _pair_ipc_error(perr)
		if late, ok := ev.(plat_ipc.Late_Answer); ok && late.ticket == ticket {
			p.started = false
			return {}, _pair_ipc_error(late.err)
		}
		if notice, ok := ev.(plat_ipc.Notice); ok && notice.kind == proto.MSG_PAIR_CODE {
			r := codec.wire_reader(notice.body)
			m := proto.dec_pair_code(&r)
			if !codec.wr_done(&r) || m.session != session || m.name != name do return {}, .Protocol
			return m.code, .None
		}
	}
}

@(private = "file")
_pair_ipc_confirm :: proc(data: rawptr, session: u32, ok: bool, code: [6]u8) -> (proto.Pair_Result, Pair_Error) {
	p := (^Pair_Ipc)(data)
	if !p.open do return {}, .No_Core
	buf: [32]u8
	w := codec.wire_writer(buf[:])
	proto.enc_pair_confirm_req(&w, {session = session, ok = ok, code = code})
	a, err := plat_ipc.client_call(&p.c, proto.MSG_PAIR_CONFIRM, codec.wire_bytes_written(&w), {
		timeout = time.Duration(PAIR_TIMEOUT_MS) * time.Millisecond,
	})
	if err.kind != .None do return {}, _pair_ipc_error(err)
	if a.kind == proto.MSG_FAIL do return {}, _pair_ipc_fail(a.body)
	if a.kind != proto.MSG_PAIR_RESULT do return {}, .Protocol
	r := codec.wire_reader(a.body)
	res := proto.dec_pair_result(&r)
	if !codec.wr_done(&r) || res.session != session do return {}, .Protocol
	_pair_ipc_drain(p)
	return res, .None
}

@(private = "file")
_pair_ipc_ask :: proc(data: rawptr, code: [6]u8, name: string, tty: posix.FD) -> bool {
	_ = data
	_ = code
	_ = name
	buf: [64]u8
	n := pair_read_answer(tty, buf[:])
	return pair_confirm_yes(buf[:n])
}

@(private = "file")
_pair_ipc_close :: proc(data: rawptr) {
	p := (^Pair_Ipc)(data)
	if p == nil do return
	_pair_ipc_drain(p)
	if p.open do plat_ipc.client_close(&p.c)
	free(p)
}

// _pair_ipc_drain takes the START request's late answer (the core answers it
// when pairing settles) so closing cannot find an unanswered request.
@(private = "file")
_pair_ipc_drain :: proc(p: ^Pair_Ipc) {
	if !p.started do return
	for {
		ev, err := plat_ipc.client_poll(&p.c, plat_ipc.NO_WAIT)
		if err.kind != .None do break
		if late, ok := ev.(plat_ipc.Late_Answer); ok && late.ticket == p.ticket {
			p.started = false
			break
		}
		if ev == nil do break
	}
}

@(private = "file")
_pair_ipc_error :: proc(err: plat_ipc.Error) -> Pair_Error {
	if err.kind == .Failed do return _pair_ipc_fail_code(err.code)
	#partial switch err.kind {
	case .No_Server, .Closed:    return .No_Core
	case .Timeout:               return .Timeout
	case .Busy:                  return .Busy
	}
	return .Protocol
}

@(private = "file")
_pair_ipc_fail :: proc(body: []u8) -> Pair_Error {
	r := codec.wire_reader(body)
	return _pair_ipc_fail_code(codec.wr_u8(&r))
}

@(private = "file")
_pair_ipc_fail_code :: proc(code: u8) -> Pair_Error {
	#partial switch proto.Fail_Code(code) {
	case .Busy:      return .Busy
	case .Forbidden: return .Forbidden
	case .Timeout:   return .Timeout
	case .Not_Found: return .No_Core
	case:            return .Bad_Request
	}
}
