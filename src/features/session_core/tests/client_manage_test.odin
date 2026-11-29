package feature_session_core_tests

// `term client ls / detach / kick` (D21): the local transport sees every
// client with its attaches, ends a client's attaches or drops the client;
// a narrowed client may not.

import "core:testing"
import ss "../../../../packages/state_sync"
import proto "../../session_proto"
import ipc "../../../platform/ipc"

@(private = "file")
_clients :: proc(conn: ^Cli) -> (rows: []proto.Client_Row, code: proto.Fail_Code) {
	cli_send(conn, proto.MSG_CLIENTS)
	f, ok := cli_answer(conn, proto.MSG_CLIENTS_RESULT, 3000)
	if !ok do return nil, .Timeout
	if f.kind == proto.MSG_FAIL do return nil, cli_fail_code(f.payload)
	r := ipc.wire_reader(f.payload)
	rows = make([]proto.Client_Row, int(ipc.wr_u32(&r)), context.temp_allocator)
	for &row in rows do row = proto.dec_client_row(&r)
	return
}

@(test)
test_client_ls_detach_and_kick :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	id := view_attached(v, view_sh(v, "echo READY; /bin/sleep 100"))
	raw, admin: Cli
	if !testing.expect(t, cli_conn(&raw) && cli_conn(&admin), "connected") do return
	defer { cli_close(&raw); cli_close(&admin) }
	ch, attached := cli_attach_channel(&raw, id, ss.Caps{.Raw_Stream})
	if !testing.expect(t, attached, "raw stream attached") do return
	rows, code := _clients(&admin)
	if !testing.expect_value(t, code, proto.Fail_Code{}) do return
	raw_id: u32
	window, raw_seen := false, false
	for row in rows {
		if row.role == .Viewer && len(row.attaches) == 1 && row.attaches[0].frames do window = true
		if row.role == .Cli && len(row.attaches) == 1 && !row.attaches[0].frames && row.attaches[0].observe {
			raw_seen, raw_id = true, row.id
		}
	}
	testing.expectf(t, window && raw_seen && len(rows) == 3, "ls shows the window with frames and the raw reader: %v", rows)
	// detach ends its attach, the client stays
	b: [8]u8
	w := ipc.wire_writer(b[:])
	proto.enc_client_detach(&w, {client = raw_id})
	cli_send(&admin, proto.MSG_CLIENT_DETACH, ipc.wire_bytes_written(&w))
	f, ok := cli_answer(&admin, proto.MSG_OK, 3000)
	testing.expect(t, ok && f.kind == proto.MSG_OK, "detached")
	closed := false
	for !closed {
		g, got := cli_frame(&raw, 3000)
		if !got do break
		closed = g.kind == ipc.STREAM_CLOSE && g.channel == ch
	}
	testing.expect(t, closed, "the raw reader's stream was closed")
	cli_send(&raw, proto.MSG_LIST)
	g, listed := cli_answer(&raw, proto.MSG_SESSIONS, 3000)
	testing.expect(t, listed && g.kind == proto.MSG_SESSIONS, "the detached client is still connected")
	// kick drops it
	k := [4]u8{u8(raw_id), u8(raw_id >> 8), u8(raw_id >> 16), u8(raw_id >> 24)}
	cli_send(&admin, proto.MSG_CLIENT_KICK, k[:])
	f2, ok2 := cli_answer(&admin, proto.MSG_OK, 3000)
	testing.expect(t, ok2 && f2.kind == proto.MSG_OK, "kicked")
	cli_send(&raw, proto.MSG_LIST)
	_, answered := cli_answer(&raw, proto.MSG_SESSIONS, 1000)
	testing.expect(t, !answered, "the kicked client is gone")
	// a narrowed client may not manage clients
	scope := [1]u32{id}
	nb: [256]u8
	nw := ipc.wire_writer(nb[:])
	proto.enc_narrow(&nw, {control = true, sessions = scope[:]})
	cli_send(&admin, proto.MSG_NARROW, ipc.wire_bytes_written(&nw))
	_, _ = cli_answer(&admin, proto.MSG_OK, 3000)
	_, refused := _clients(&admin)
	testing.expect_value(t, refused, proto.Fail_Code.Forbidden)
}

@(test)
test_client_revoke :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	id := view_attached(v, view_sh(v, "echo READY; /bin/sleep 100"))
	guest, admin: Cli
	if !testing.expect(t, cli_conn(&guest) && cli_conn(&admin), "connected") do return
	defer { cli_close(&guest); cli_close(&admin) }

	scope := [1]u32{id}
	nb: [256]u8
	nw := ipc.wire_writer(nb[:])
	proto.enc_narrow(&nw, {control = true, sessions = scope[:]})
	cli_send(&guest, proto.MSG_NARROW, ipc.wire_bytes_written(&nw))
	fn, okn := cli_answer(&guest, proto.MSG_OK, 3000)
	if !testing.expect(t, okn && fn.kind == proto.MSG_OK, "guest narrowed") do return

	ch, attached := cli_attach_channel(&guest, id, ss.Caps{.Raw_Stream})
	if !testing.expect(t, attached, "guest stream attached") do return

	sb: [128]u8
	sw := ipc.wire_writer(sb[:])
	proto.enc_send_req(&sw, {id = id, bytes = transmute([]u8)string("hi")})
	cli_send(&guest, proto.MSG_SEND, ipc.wire_bytes_written(&sw))
	fs, oks := cli_answer(&guest, proto.MSG_OK, 3000)
	if !testing.expect(t, oks && fs.kind == proto.MSG_OK, "guest send ok") do return

	guest_id := _find_guest_client_id(t, &admin)
	if guest_id == 0 do return

	_test_revoke_permissions(t, &guest, &admin, guest_id)
	_test_revoked_client_state(t, &guest, &admin, guest_id, ch, id)
}

@(private = "file")
_find_guest_client_id :: proc(t: ^testing.T, admin: ^Cli) -> u32 {
	rows, code := _clients(admin)
	if !testing.expect_value(t, code, proto.Fail_Code{}) do return 0
	for row in rows {
		if row.role == .Cli && len(row.attaches) == 1 && row.attaches[0].observe do return row.id
	}
	testing.expect(t, false, "guest client not found")
	return 0
}

@(private = "file")
_test_revoke_permissions :: proc(t: ^testing.T, guest, admin: ^Cli, guest_id: u32) {
	k_guest := [4]u8{u8(guest_id), u8(guest_id >> 8), u8(guest_id >> 16), u8(guest_id >> 24)}
	cli_send(guest, proto.MSG_CLIENT_REVOKE, k_guest[:])
	fg, okg := cli_answer(guest, proto.MSG_FAIL, 3000)
	testing.expect(t, okg && fg.kind == proto.MSG_FAIL && cli_fail_code(fg.payload) == .Forbidden, "guest cannot revoke")

	k_unknown := [4]u8{99, 99, 0, 0}
	cli_send(admin, proto.MSG_CLIENT_REVOKE, k_unknown[:])
	fu, oku := cli_answer(admin, proto.MSG_FAIL, 3000)
	testing.expect(t, oku && fu.kind == proto.MSG_FAIL && cli_fail_code(fu.payload) == .Not_Found, "revoke unknown fails Not_Found")

	cli_send(admin, proto.MSG_CLIENT_REVOKE, k_guest[:])
	fr, okr := cli_answer(admin, proto.MSG_OK, 3000)
	testing.expect(t, okr && fr.kind == proto.MSG_OK, "revoke guest ok")
}

@(private = "file")
_test_revoked_client_state :: proc(t: ^testing.T, guest, admin: ^Cli, guest_id, ch, id: u32) {
	closed := false
	for !closed {
		g, got := cli_frame(guest, 3000)
		if !got do break
		closed = g.kind == ipc.STREAM_CLOSE && g.channel == ch
	}
	testing.expect(t, closed, "guest stream was closed on revoke")

	cli_send(guest, proto.MSG_LIST)
	fl, okl := cli_answer(guest, proto.MSG_SESSIONS, 3000)
	if testing.expect(t, okl && fl.kind == proto.MSG_SESSIONS, "guest still connected, LIST answers") {
		r := ipc.wire_reader(fl.payload)
		testing.expect_value(t, ipc.wr_u32(&r), 0)
	}

	sb: [128]u8
	sw := ipc.wire_writer(sb[:])
	proto.enc_send_req(&sw, {id = id, bytes = transmute([]u8)string("hi2")})
	cli_send(guest, proto.MSG_SEND, ipc.wire_bytes_written(&sw))
	fs2, oks2 := cli_answer(guest, proto.MSG_FAIL, 3000)
	testing.expect(t, oks2 && fs2.kind == proto.MSG_FAIL && cli_fail_code(fs2.payload) == .Forbidden, "guest send after revoke is Forbidden")

	scope := [1]u32{id}
	nb: [256]u8
	nw := ipc.wire_writer(nb[:])
	proto.enc_narrow(&nw, {control = true, sessions = scope[:]})
	cli_send(guest, proto.MSG_NARROW, ipc.wire_bytes_written(&nw))
	fn2, okn2 := cli_answer(guest, proto.MSG_FAIL, 3000)
	testing.expect(t, okn2 && fn2.kind == proto.MSG_FAIL && cli_fail_code(fn2.payload) == .Forbidden, "guest narrow after revoke is Forbidden")
}
