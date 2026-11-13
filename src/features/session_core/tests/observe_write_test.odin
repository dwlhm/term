package feature_session_core_tests

// An observe attach is read-only: viewer writes never reach the PTY, end a
// lease, or change the core terminal's cell size.

import "core:testing"
import session "../../session"
import proto "../../session_proto"
import ipc "../../../platform/ipc"

@(private = "file")
_observe_write_attach :: proc(conn: ^Cli, id: u32, observe: bool) -> (u32, bool) {
	if !cli_conn(conn) do return 0, false
	b: [64]u8
	w := ipc.wire_writer(b[:])
	proto.enc_attach(&w, {id = id, size = {cols = 80, rows = 24}, observe = observe})
	cli_send(conn, proto.MSG_ATTACH, ipc.wire_bytes_written(&w))
	for {
		f, got := cli_frame(conn, 3000)
		if !got do return 0, false
		if f.kind != proto.MSG_ATTACHED do continue
		r := ipc.wire_reader(f.payload)
		got_id, channel := ipc.wr_u32(&r), ipc.wr_u32(&r)
		return channel, got_id == id
	}
}

// A request behind the write on one connection proves the core handled it.
@(private = "file")
_observe_write_flush :: proc(conn: ^Cli) -> bool {
	cli_send(conn, proto.MSG_LIST)
	f, ok := cli_answer(conn, proto.MSG_SESSIONS, 3000)
	return ok && f.kind == proto.MSG_SESSIONS
}

@(private = "file")
_observe_send_facts :: proc(conn: ^Cli, channel: u32, cell_w, cell_h: u16) {
	b: [4]u8
	w := ipc.wire_writer(b[:])
	proto.enc_facts(&w, {cell_w = cell_w, cell_h = cell_h})
	cli_stream(conn, channel, proto.MSG_V_FACTS, ipc.wire_bytes_written(&w))
}

@(private = "file")
_observe_controller :: proc(id: u32) -> string {
	rows: [16]proto.Session_Row
	for row in cli_list_rows(rows[:]) do if row.id == id do return row.controller
	return ""
}

@(private = "file")
_observe_no_takeover :: proc(conn: ^Cli) -> bool {
	for _ in 0..<5 {
		f, ok := cli_frame(conn, 50)
		if !ok || f.kind != proto.MSG_LEASE_EVENT do continue
		r := ipc.wire_reader(f.payload)
		if proto.dec_lease_event(&r).kind == .Takeover do return false
	}
	return true
}

@(test)
test_observe_input_never_reaches_pty :: proc(t: ^testing.T) {
	tiers := tiers_start()
	v := view_open()
	s := view_sh(v, "/bin/cat")
	id := view_attached(v, s)
	observer: Cli
	channel, attached := _observe_write_attach(&observer, id, true)
	testing.expect(t, attached, "observer attached")

	cli_stream(&observer, channel, proto.MSG_V_INPUT, transmute([]u8)string("OBSERVE\r"))
	testing.expect(t, _observe_write_flush(&observer), "observer input processed")
	session.session_write_string(s, "NORMAL\r")
	testing.expect(t, view_wait_screen(v, s, "NORMAL", 5000), "normal input reaches the program")
	testing.expect(t, !contains(screen_text(s), "OBSERVE"), "observe input never reaches the program")

	cli_close(&observer)
	view_close(v)
	testing.expect(t, tiers_stop(tiers), "tiers end")
}

@(test)
test_observe_reply_never_reaches_pty :: proc(t: ^testing.T) {
	tiers := tiers_start()
	v := view_open()
	s := view_sh(v, "/bin/cat")
	id := view_attached(v, s)
	observer: Cli
	channel, attached := _observe_write_attach(&observer, id, true)
	testing.expect(t, attached, "observer attached")

	cli_stream(&observer, channel, proto.MSG_V_REPLY, transmute([]u8)string("REPLY_OBSERVE\r"))
	testing.expect(t, _observe_write_flush(&observer), "observer reply processed")
	session.session_write_string(s, "REPLY_NORMAL\r")
	testing.expect(t, view_wait_screen(v, s, "REPLY_NORMAL", 5000), "normal input reaches the program")
	testing.expect(t, !contains(screen_text(s), "REPLY_OBSERVE"), "observe reply never reaches the program")

	cli_close(&observer)
	view_close(v)
	testing.expect(t, tiers_stop(tiers), "tiers end")
}

@(test)
test_observe_takeover_preserves_lease :: proc(t: ^testing.T) {
	tiers := tiers_start()
	v := view_open()
	s := view_sh(v, "echo READY; /bin/sleep 100")
	id := view_attached(v, s)
	owner, observer: Cli
	testing.expect(t, cli_conn(&owner), "lease owner connected")
	channel, attached := _observe_write_attach(&observer, id, true)
	testing.expect(t, attached, "observer attached")

	b: [128]u8
	w := ipc.wire_writer(b[:])
	proto.enc_lease_req(&w, {id = id, owner = "flow:observe"})
	cli_send(&owner, proto.MSG_LEASE, ipc.wire_bytes_written(&w))
	f, answered := cli_answer(&owner, proto.MSG_OK, 3000)
	testing.expect(t, answered && f.kind == proto.MSG_OK, "lease acquired")
	testing.expect_value(t, _observe_controller(id), "flow:observe")

	cli_stream(&observer, channel, proto.MSG_V_TAKEOVER)
	testing.expect(t, _observe_write_flush(&observer), "observer takeover processed")
	testing.expect(t, _observe_no_takeover(&owner), "no Takeover lease event")
	testing.expect_value(t, _observe_controller(id), "flow:observe")

	cli_close(&observer)
	cli_close(&owner)
	view_close(v)
	testing.expect(t, tiers_stop(tiers), "tiers end")
}

@(test)
test_observe_facts_preserve_cell_size :: proc(t: ^testing.T) {
	tiers := tiers_start()
	v := view_open()
	s := view_sh(v, "/bin/stty -echo -icanon min 1 time 0; n=0; " +
		"while /bin/dd bs=1 count=1 2>/dev/null >/dev/null; do " +
		"printf '\\033[16t'; r=$(/bin/dd bs=10 count=1 2>/dev/null); r=${r#*6;}; " +
		"n=$((n+1)); printf 'CELL%d=%s\\n' \"$n\" \"${r%t}\"; done")
	id := view_attached(v, s)
	writer, observer: Cli
	writer_channel, writer_attached := _observe_write_attach(&writer, id, false)
	observer_channel, observer_attached := _observe_write_attach(&observer, id, true)
	testing.expect(t, writer_attached && observer_attached, "writer and observer attached")

	_observe_send_facts(&writer, writer_channel, 11, 22)
	testing.expect(t, _observe_write_flush(&writer), "writer facts processed")
	session.session_write_string(s, "\n")
	testing.expect(t, view_wait_screen(v, s, "CELL1=22;11", 5000), "writer establishes the cell size")

	_observe_send_facts(&observer, observer_channel, 33, 44)
	testing.expect(t, _observe_write_flush(&observer), "observer facts processed")
	session.session_write_string(s, "\n")
	testing.expect(t, view_wait_screen(v, s, "CELL2=", 5000), "second cell-size query answered")
	text := screen_text(s)
	testing.expect(t, contains(text, "CELL2=22;11"), "observe facts leave the cell size unchanged")
	testing.expect(t, !contains(text, "44;33"), "observe cell size never reaches the core")

	cli_close(&observer)
	cli_close(&writer)
	view_close(v)
	testing.expect(t, tiers_stop(tiers), "tiers end")
}
