package feature_session_core_tests

// An observe attach is read-only: viewer writes never reach the PTY, end a
// lease, or change the core terminal's cell size; a raw-stream attach is
// always one (Q4).

import "core:testing"
import session "../../session"
import proto "../../../../packages/session_wire"
import ss "../../../../packages/state_sync"
import ipc "../../../../packages/ipc"
import codec "../../../../packages/ipc/codec"

@(private = "file")
_observe_write_attach :: proc(conn: ^Cli, id: u32, observe: bool, caps := CLI_SYNC_CAPS) -> (u32, bool) {
	if !cli_conn(conn) do return 0, false
	return cli_attach_channel(conn, id, caps, observe)
}

// A request behind the write on one connection proves the core handled it.
@(private = "file")
_observe_write_flush :: proc(conn: ^Cli) -> bool {
	cli_send(conn, proto.MSG_LIST)
	f, ok := cli_answer(conn, proto.MSG_SESSIONS, 3000)
	return ok && f.kind == proto.MSG_SESSIONS
}

// _observe_send_cells resizes from an attach to 80x24 cells of cell_w x cell_h pixels.
@(private = "file")
_observe_send_cells :: proc(conn: ^Cli, channel: u32, cell_w, cell_h: u16) {
	b: [8]u8
	w := codec.wire_writer(b[:])
	proto.enc_size(&w, {cols = 80, rows = 24, xpixel = 80 * cell_w, ypixel = 24 * cell_h})
	cli_stream(conn, channel, proto.MSG_V_RESIZE, codec.wire_bytes_written(&w))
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
		r := codec.wire_reader(f.payload)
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

	cli_type(&observer, channel, "OBSERVE\r")
	testing.expect(t, _observe_write_flush(&observer), "observer input processed")
	session.session_write_string(s, "NORMAL\r")
	testing.expect(t, view_wait_screen(v, s, "NORMAL", 5000), "normal input reaches the program")
	testing.expect(t, !contains(screen_text(s), "OBSERVE"), "observe input never reaches the program")

	cli_close(&observer)
	view_close(v)
	testing.expect(t, tiers_stop(tiers), "tiers end")
}

// A raw-stream attach reads the program's bytes and can type nothing, even
// when it did not ask to observe.
@(test)
test_raw_stream_attach_is_read_only :: proc(t: ^testing.T) {
	tiers := tiers_start()
	v := view_open()
	s := view_sh(v, "/bin/cat")
	id := view_attached(v, s)
	raw: Cli
	channel, attached := _observe_write_attach(&raw, id, false, ss.Caps{.Raw_Stream})
	testing.expect(t, attached, "raw stream attached")

	cli_type(&raw, channel, "RAW_TYPED\r")
	testing.expect(t, _observe_write_flush(&raw), "raw attach input processed")
	session.session_write_string(s, "RAW_NORMAL\r")
	testing.expect(t, view_wait_screen(v, s, "RAW_NORMAL", 5000), "normal input reaches the program")
	testing.expect(t, !contains(screen_text(s), "RAW_TYPED"), "a raw stream attach never types")
	got := false
	for !got {
		f, ok := cli_frame(&raw, 3000)
		if !ok do break
		got = f.kind == ipc.STREAM_DATA && f.channel == channel && contains(string(f.payload), "RAW_NORMAL")
	}
	testing.expect(t, got, "the raw stream carries the program's bytes")

	cli_close(&raw)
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
	w := codec.wire_writer(b[:])
	proto.enc_lease_req(&w, {id = id, owner = "flow:observe"})
	cli_send(&owner, proto.MSG_LEASE, codec.wire_bytes_written(&w))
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
test_observe_resize_preserves_cell_size :: proc(t: ^testing.T) {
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

	_observe_send_cells(&writer, writer_channel, 11, 22)
	testing.expect(t, _observe_write_flush(&writer), "writer resize processed")
	session.session_write_string(s, "\n")
	testing.expect(t, view_wait_screen(v, s, "CELL1=22;11", 5000), "writer establishes the cell size")

	_observe_send_cells(&observer, observer_channel, 33, 44)
	testing.expect(t, _observe_write_flush(&observer), "observer resize processed")
	session.session_write_string(s, "\n")
	testing.expect(t, view_wait_screen(v, s, "CELL2=", 5000), "second cell-size query answered")
	text := screen_text(s)
	testing.expect(t, contains(text, "CELL2=22;11"), "an observer's resize leaves the cell size unchanged")
	testing.expect(t, !contains(text, "44;33"), "observe cell size never reaches the core")

	cli_close(&observer)
	cli_close(&writer)
	view_close(v)
	testing.expect(t, tiers_stop(tiers), "tiers end")
}
