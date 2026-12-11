package feature_session_core_tests

// A grant is checked on every use, not once at ATTACH: an attach whose
// grant no longer covers its session (narrowed away, expired) is closed
// before the next frame goes out. It is checked as the use it was admitted
// as, so CREATE's own attach lives as long as the grant to create does.

import "core:testing"
import "core:time"
import proto "../../../../packages/session_wire"
import ipc "../../../../packages/ipc"
import codec "../../../../packages/ipc/codec"

@(private = "file")
TICKER :: "echo READY; while :; do echo TICK; sleep 0.05; done"

// _closed_within: channel ch of conn was closed within ms.
@(private = "file")
_closed_within :: proc(conn: ^Cli, ch: u32, ms: int) -> (closed: bool, reason: string) {
	deadline := time.tick_now()._nsec + i64(ms) * 1_000_000
	for time.tick_now()._nsec < deadline {
		f, got := cli_frame(conn, 200)
		if !got do continue
		if f.kind == ipc.STREAM_CLOSE && f.channel == ch do return true, string(f.payload)
	}
	return false, ""
}

@(test)
test_narrowing_away_a_session_closes_its_attach :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	id := view_attached(v, view_sh(v, TICKER))
	if !testing.expect(t, wait_cli_screen(id, "READY"), "a ticking session") do return
	conn: Cli
	if !testing.expect(t, cli_conn(&conn), "connected") do return
	defer cli_close(&conn)
	ch, attached := cli_attach_channel(&conn, id)
	if !testing.expect(t, attached, "attached") do return
	lost := audit_count(`"event":"detach"`, `"reason":"the grant no longer covers this session"`)
	b: [4096]u8
	other := [1]u32{id + 1000}
	cli_send(&conn, proto.MSG_NARROW, narrow_body(b[:], false, false, false, other[:]))
	closed, reason := _closed_within(&conn, ch, 3000)
	testing.expectf(t, closed, "the attach closes once the grant no longer covers session %d", id)
	testing.expectf(t, closed && reason == "the grant no longer covers this session", "and says why: %q", reason)
	testing.expect_value(t, audit_count(`"event":"detach"`, `"reason":"the grant no longer covers this session"`), lost + 1)
}

@(test)
test_an_expired_grant_closes_its_attach :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	id := view_attached(v, view_sh(v, TICKER))
	if !testing.expect(t, wait_cli_screen(id, "READY"), "a ticking session") do return
	conn: Cli
	if !testing.expect(t, cli_conn(&conn), "connected") do return
	defer cli_close(&conn)
	b: [4096]u8
	cli_send(&conn, proto.MSG_NARROW, narrow_body(b[:], false, false, true, nil, 400 * time.Millisecond))
	f, ok := cli_answer(&conn, proto.MSG_OK, 3000)
	if !testing.expect(t, ok && f.kind == proto.MSG_OK, "narrowed to 400 ms") do return
	ch, attached := cli_attach_channel(&conn, id)
	if !testing.expect(t, attached, "attached while the grant lasts") do return
	closed, _ := _closed_within(&conn, ch, 3000)
	testing.expect(t, closed, "the attach closes when the grant expires")
}

@(test)
test_a_created_session_stays_attached_without_observe :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	conn: Cli
	if !testing.expect(t, cli_conn(&conn), "connected") do return
	defer cli_close(&conn)
	b: [4096]u8
	cli_send(&conn, proto.MSG_NARROW, narrow_body(b[:], true, true, false, nil, principal = "ssh:laptop"))
	f, ok := cli_answer(&conn, proto.MSG_OK, 3000)
	if !testing.expect(t, ok && f.kind == proto.MSG_OK, "narrowed like `transport stdio --create`") do return
	s: [256]u8
	w := codec.wire_writer(s[:])
	spec: proto.Spawn_Msg
	spec.argv[0], spec.argv[1], spec.argv[2], spec.argc, spec.cols, spec.rows = "/bin/sh", "-c", TICKER, 3, 80, 24
	proto.enc_spawn(&w, &spec)
	cli_send(&conn, proto.MSG_CREATE, codec.wire_bytes_written(&w))
	g, created := cli_answer(&conn, proto.MSG_ATTACHED, 3000)
	if !testing.expect(t, created && g.kind == proto.MSG_ATTACHED, "created and attached") do return
	r := codec.wire_reader(g.payload)
	_ = codec.wr_u32(&r)
	ch := codec.wr_u32(&r)
	closed, reason := _closed_within(&conn, ch, 1000)
	testing.expectf(t, !closed, "CREATE's own attach stays open: %q", reason)
}

// A wait answered after its grant expired is refused, not answered.
@(test)
test_a_watch_outliving_its_grant_is_refused :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	id := view_attached(v, view_sh(v, "echo READY; sleep 1; exit 3"))
	if !testing.expect(t, wait_cli_screen(id, "READY"), "a session that exits in a second") do return
	conn: Cli
	if !testing.expect(t, cli_conn(&conn), "connected") do return
	defer cli_close(&conn)
	b: [4096]u8
	cli_send(&conn, proto.MSG_NARROW, narrow_body(b[:], false, false, true, nil, 300 * time.Millisecond))
	f, ok := cli_answer(&conn, proto.MSG_OK, 3000)
	if !testing.expect(t, ok && f.kind == proto.MSG_OK, "narrowed to 300 ms") do return
	w := codec.wire_writer(b[:])
	proto.enc_watch_req(&w, {id = id, events = {.Exit}, timeout_ms = 5000})
	cli_send(&conn, proto.MSG_WATCH, codec.wire_bytes_written(&w))
	g, answered := cli_answer(&conn, proto.MSG_WATCH_RESULT, 5000)
	if !testing.expect(t, answered, "the watch is answered") do return
	testing.expectf(t, g.kind == proto.MSG_FAIL && cli_fail_code(g.payload) == .Forbidden, "with Forbidden once the grant expired: kind %d", g.kind)
}
