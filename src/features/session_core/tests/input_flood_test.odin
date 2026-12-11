package feature_session_core_tests

// One holder serves every session. Flooding input into a program that never
// reads stdin must not make the core drop the holder, so every other session
// keeps working (audit finding #12, SS29).

import "core:fmt"
import "core:testing"
import "core:time"
import session "../../session"
import proto "../../../../packages/session_wire"
import codec "../../../../packages/ipc/codec"

FLOOD_BYTES :: 16 << 20
FLOOD_CHUNK :: 64 << 10

@(private = "file")
_flood :: proc(v: ^View, sess: ^session.Terminal_Session, deadline_ms: int) -> bool {
	chunk: [FLOOD_CHUNK]u8
	for &b in chunk do b = 'x'
	deadline := time.tick_now()._nsec + i64(deadline_ms) * 1_000_000
	for sent := 0; sent < FLOOD_BYTES; sent += FLOOD_CHUNK {
		if time.tick_now()._nsec >= deadline do return false
		session.session_write(sess, chunk[:])
		view_pump(v, 1)
	}
	return true
}

// _rows_running: every listed session is still running in the core's view.
@(private = "file")
_rows_running :: proc(want: int) -> bool {
	conn: Cli
	if !cli_conn(&conn) do return false
	defer cli_close(&conn)
	cli_send(&conn, proto.MSG_LIST, nil)
	f, got := cli_answer(&conn, proto.MSG_SESSIONS, 3000)
	if !got do return false
	r := codec.wire_reader(f.payload)
	n := int(codec.wr_u32(&r))
	if n != want do return false
	for _ in 0..<n {
		row := proto.dec_row(&r)
		if !r.ok || row.state == .Exit || !pid_alive(row.pid) do return false
	}
	return true
}

@(test)
test_input_flood_keeps_other_sessions_alive :: proc(t: ^testing.T) {
	tiers := tiers_start()
	v := view_open()
	sleeper := view_spawn(v, {"/bin/sleep", "100"})
	echo := view_spawn(v, {"/bin/cat"})
	testing.expect(t, view_attached(v, sleeper) != 0, "sleeper attached")
	testing.expect(t, view_attached(v, echo) != 0, "echo attached")

	session.session_write_string(echo, "ALIVE1\r")
	testing.expect(t, view_wait_screen(v, echo, "ALIVE1", 5000), "echo works before the flood")

	testing.expect(t, _flood(v, sleeper, 20_000), "flood finished in time")

	for marker in ([]string{"ALIVE2", "ALIVE3"}) {
		session.session_write_string(echo, fmt.tprintf("%s\r", marker))
		testing.expect(t, view_wait_screen(v, echo, marker, 10_000), "echo keeps working after the flood")
	}
	testing.expect(t, _rows_running(2), "the core still runs both sessions")

	view_close(v)
	testing.expect(t, tiers_stop(tiers), "tiers end")
}
