package feature_session_core_tests

// Tests R1, R2, R4, R5: term session resize core mechanics (spec 4.5, R1–R5).

import "core:strings"
import "core:testing"
import proto "../../../../packages/session_wire"
import codec "../../../../packages/ipc/codec"

@(private = "file")
_send_size :: proc(
	conn: ^Cli,
	id: u32,
	cols, rows: u16,
) -> (ok: bool, fail_code: proto.Fail_Code, fail_msg: string) {
	buf: [32]u8
	w := codec.wire_writer(buf[:])
	proto.enc_size_req(&w, {id = id, size = {cols = cols, rows = rows}})
	cli_send(conn, proto.MSG_SESSION_SIZE, codec.wire_bytes_written(&w))
	f, got := cli_answer(conn, proto.MSG_OK, 3000)
	if !got do return false, .Timeout, "timeout"
	if f.kind == proto.MSG_OK do return true, .Bad_Request, ""
	return false, cli_fail_code(f.payload), cli_fail_reason(f.payload)
}

@(test)
test_R1_resize_background_session :: proc(t: ^testing.T) {
	tiers := tiers_start()
	v := view_open()
	s := view_sh(v, "echo READY; /bin/sleep 100")
	id := view_attached(v, s)
	// Detach view to make it a background session
	view_close(v)
	defer tiers_stop(tiers)

	conn: Cli
	testing.expect(t, cli_conn(&conn))
	defer cli_close(&conn)

	ok, _, _ := _send_size(&conn, id, 100, 30)
	testing.expect(t, ok, "resize background session ok")

	// Snapshot reflects new size
	buf: [32]u8
	w := codec.wire_writer(buf[:])
	proto.enc_snapshot_req(&w, {id = id, history = 0, since = -1})
	cli_send(&conn, proto.MSG_SNAPSHOT, codec.wire_bytes_written(&w))
	f, got := cli_answer(&conn, proto.MSG_SNAPSHOT_RESULT, 3000)
	testing.expect(t, got)
	r := codec.wire_reader(f.payload)
	snap := proto.dec_snapshot(&r, context.temp_allocator)
	testing.expect_value(t, snap.cols, 100)
	testing.expect_value(t, snap.rows, 30)
}

@(test)
test_R2_resize_window_attached_fails :: proc(t: ^testing.T) {
	tiers := tiers_start()
	v := view_open()
	s := view_sh(v, "echo READY; /bin/sleep 100")
	id := view_attached(v, s)
	defer { view_close(v); tiers_stop(tiers) }

	conn: Cli
	testing.expect(t, cli_conn(&conn))
	defer cli_close(&conn)

	// Session is attached in view v (non-observe)
	ok, code, msg := _send_size(&conn, id, 90, 25)
	testing.expect(t, !ok, "resize attached session fails")
	testing.expect_value(t, code, proto.Fail_Code.Busy)
	testing.expect(t, strings.contains(msg, "a window shows session"))
	testing.expect(t, strings.contains(msg, "resize the pane"))
}

@(test)
test_R4_resize_during_lease_rejected :: proc(t: ^testing.T) {
	tiers := tiers_start()
	v := view_open()
	s := view_sh(v, "echo READY; /bin/sleep 100")
	id := view_attached(v, s)
	view_close(v)
	defer tiers_stop(tiers)

	conn1, conn2: Cli
	testing.expect(t, cli_conn(&conn1))
	testing.expect(t, cli_conn(&conn2))
	defer { cli_close(&conn1); cli_close(&conn2) }

	// conn1 leases session
	lbuf: [64]u8
	lw := codec.wire_writer(lbuf[:])
	proto.enc_lease_req(&lw, {id = id, owner = "flow:test"})
	cli_send(&conn1, proto.MSG_LEASE, codec.wire_bytes_written(&lw))
	_, leased := cli_answer(&conn1, proto.MSG_OK, 3000)
	testing.expect(t, leased, "leased")

	// conn2 tries to resize -> rejected with Busy
	ok, code, msg := _send_size(&conn2, id, 100, 30)
	testing.expect(t, !ok, "rejected during lease")
	testing.expect_value(t, code, proto.Fail_Code.Busy)
	testing.expect(t, strings.contains(msg, "flow:test"))
}

@(test)
test_R5_resize_rapid_succession :: proc(t: ^testing.T) {
	tiers := tiers_start()
	v := view_open()
	s := view_sh(v, "echo READY; /bin/sleep 100")
	id := view_attached(v, s)
	view_close(v)
	defer tiers_stop(tiers)

	conn: Cli
	testing.expect(t, cli_conn(&conn))
	defer cli_close(&conn)

	// Send 20 rapid resizes
	for i in 1..=20 {
		cols := u16(80 + i)
		rows := u16(24 + (i % 5))
		ok, _, _ := _send_size(&conn, id, cols, rows)
		testing.expect(t, ok)
	}

	// Final size corresponds to 20th resize (cols = 100, rows = 24)
	buf: [32]u8
	w := codec.wire_writer(buf[:])
	proto.enc_snapshot_req(&w, {id = id, history = 0, since = -1})
	cli_send(&conn, proto.MSG_SNAPSHOT, codec.wire_bytes_written(&w))
	f, got := cli_answer(&conn, proto.MSG_SNAPSHOT_RESULT, 3000)
	testing.expect(t, got)
	r := codec.wire_reader(f.payload)
	snap := proto.dec_snapshot(&r, context.temp_allocator)
	testing.expect_value(t, snap.cols, 100)
	testing.expect_value(t, snap.rows, 24)
}

// In-band resize (?2048, https://gist.github.com/rockorager/e695fb2924d36b2bcf1fff4a3704bd83):
// "The terminal MUST NOT send notifications until the internal resize is
// complete ... the terminal must be prepared for the TTY and application to
// behave at the new size prior to sending the sequence". The program reads
// the report, then asks the PTY its size: it must already be the new one.
@(test)
test_in_band_resize_report_follows_the_pty_resize :: proc(t: ^testing.T) {
	tiers := tiers_start()
	v := view_open()
	// min 0 time 50: a read gives up after 5 s, so a missing report ends the program.
	s := view_sh(v, "/bin/stty -echo -icanon min 0 time 50; printf '\\033[?2048h'; " +
		"/bin/dd bs=64 count=1 2>/dev/null >/dev/null; printf 'READY\\n'; " +
		"r=$(/bin/dd bs=64 count=1 2>/dev/null); printf 'GOT=%s SIZE=%s\\n' \"${r#?}\" \"$(/bin/stty size)\"; " +
		"/bin/sleep 100")
	id := view_attached(v, s)
	_, ready := snap_until(id, "READY")
	testing.expect(t, ready, "the program enabled ?2048 and read the first report")
	view_close(v) // a background session: MSG_SESSION_SIZE resizes it
	defer tiers_stop(tiers)

	conn: Cli
	testing.expect(t, cli_conn(&conn))
	defer cli_close(&conn)
	ok, _, _ := _send_size(&conn, id, 100, 30)
	testing.expect(t, ok, "resize answered OK")
	_, got := snap_until(id, "SIZE=30 100")
	testing.expect(t, got, "the report reached the program after the PTY had the new size")
	_, report := snap_until(id, "GOT=[48;30;100;")
	testing.expect(t, report, "the report carries the new size")
}
