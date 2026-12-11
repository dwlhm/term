package feature_session_core

// Channel-0 requests that act on one session by id without attaching
// (agents: `term session kill|observe`; send, signal and resize are the
// engine's: core_engine.odin). Each answers OK, FAIL or a result.

import "core:strings"
import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"
import terminal "../../../packages/vt"
import codec "../../../packages/ipc/codec"
import hl "../../../packages/headless"

core_viewer_kill :: proc(c: ^Core, req: ^ipc.Request) {
	id: u32
	if !ipc.request_decode(req, &id, proto.dec_id) do return
	s := _target(c, req, id, false)
	if s == nil do return
	core_session_kill(c, s)
	_ok(c, req)
}

// core_viewer_shutdown ends every session and asks the core to exit.
core_viewer_shutdown :: proc(c: ^Core, req: ^ipc.Request) {
	for &s in c.sessions {
		if s.used do core_session_kill(c, &s)
	}
	_ok(c, req)
	core_request_shutdown()
}

@(private = "file")
_observe_pack_result :: proc(
	c: ^Core,
	s: ^Core_Session,
	title_buf: []u8,
) -> proto.Observe_Result {
	cols := u16(s.sess.term.grid.col_count)
	rows := u16(s.sess.term.grid.row_count)
	is_alt := terminal.terminal_in_alt_screen(&s.sess.term)
	ps := proto.Prompt_State(s.sess.term.parser.prompt_state)
	row := core_row_get(c, s, title_buf)
	max_len := max(0, CORE_ANSWER_MAX - 4096)
	text_len := min(len(c.text), max_len)
	text_slice := c.text[len(c.text) - text_len:]
	return {
		row           = row,
		cols          = cols,
		rows          = rows,
		is_alt        = is_alt,
		prompt_state  = ps,
		has_cmd_exit  = s.sess.term.parser.has_cmd_exit,
		cmd_exit_code = s.sess.term.parser.last_cmd_exit,
		cmd_seq       = s.sess.term.parser.cmd_seq,
		text          = string(text_slice),
	}
}

// core_viewer_observe pulls an atomic, zero-side-effect snapshot of session.
core_viewer_observe :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Observe_Request
	if !ipc.request_decode(req, &m, proto.dec_observe_req) do return
	s := _target(c, req, m.id, false)
	if s == nil do return

	clear(&c.text)
	b := strings.Builder{buf = c.text}
	h_max := int(min(m.lines, CORE_TEXT_HISTORY_MAX))
	terminal.terminal_text(&s.sess.term, &b, h_max)
	c.text = b.buf

	title_buf: [256]u8
	res := _observe_pack_result(c, s, title_buf[:])
	w := codec.wire_writer(c.msg)
	proto.enc_observe_result(&w, res)
	ipc.reply(&c.srv, req^, codec.wire_bytes_written(&w))
}

// _target finds session id and answers FAIL when it is unknown, or (live)
// has exited.
@(private)
_target :: proc(c: ^Core, req: ^ipc.Request, id: u32, live: bool) -> ^Core_Session {
	s := core_session_find(c, id)
	switch {
	case s == nil:            core_viewer_fail(c, req, .Not_Found, "no such session")
	case live && hl.session_exited(s.sess):    core_viewer_fail(c, req, .Exited, "session has exited")
	case:                     return s
	}
	return nil
}
