package feature_session_core_tests

// W4-6b: NARROW's remote bit is a one-way door. An inbound bridge marks its
// connection Remote; local-only expiry then stops granting anything to it,
// and no later NARROW may bring it back to Local.

import "core:encoding/json"
import "core:os"
import "core:strings"
import "core:testing"
import proto "../../../../packages/session_wire"
import rt "../../session_runtime"
import codec "../../../../packages/ipc/codec"

_narrow_remote :: proc(conn: ^Cli, c: proto.Contract, principal: string, remote: bool) -> (code: proto.Fail_Code, reason: string) {
	b: [4096]u8
	w := codec.wire_writer(b[:])
	proto.enc_narrow(&w, {contract = c, principal = principal, remote = remote})
	cli_send(conn, proto.MSG_NARROW, codec.wire_bytes_written(&w))
	f, ok := cli_answer(conn, proto.MSG_OK, 3000)
	if !ok do return .Timeout, ""
	if f.kind == proto.MSG_OK do return {}, ""
	return cli_fail_code(f.payload), cli_fail_reason(f.payload)
}

_read_body :: proc(id: u32) -> [8]u8 {
	return {0 = u8(id), 1 = u8(id >> 8), 2 = u8(id >> 16), 3 = u8(id >> 24)}
}

@(private = "file")
_client_rows :: proc(conn: ^Cli) -> []proto.Client_Row {
	cli_send(conn, proto.MSG_CLIENTS)
	f, ok := cli_answer(conn, proto.MSG_CLIENTS_RESULT, 3000)
	if !ok || f.kind != proto.MSG_CLIENTS_RESULT do return nil
	r := codec.wire_reader(f.payload)
	rows := make([]proto.Client_Row, int(codec.wr_u32(&r)), context.temp_allocator)
	for &row in rows do row = proto.dec_client_row(&r)
	return rows
}

@(private = "file")
_audit_entries :: proc() -> []rt.Audit_Entry {
	buf: [512]u8
	path, perr := rt.log_path(buf[:], rt.AUDIT_LOG)
	if perr.kind != .None do return nil
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil do return nil
	out := make([dynamic]rt.Audit_Entry, context.temp_allocator)
	for line in strings.split_lines(string(data), context.temp_allocator) {
		trimmed := strings.trim_space(line)
		if len(trimmed) == 0 do continue
		e: rt.Audit_Entry
		if json.unmarshal(transmute([]u8)trimmed, &e, .JSON, context.temp_allocator) == nil do append(&out, e)
	}
	return out[:]
}

@(private = "file")
_find_audit :: proc(event, principal: string) -> (entry: rt.Audit_Entry, ok: bool) {
	for e in _audit_entries() {
		if e.event == event && e.principal == principal do return e, true
	}
	return
}

@(test)
test_narrow_remote_marks_the_client_and_stops_local_only :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	id := view_attached(v, view_sh(v, "echo REMOTE_READY; /bin/sleep 100"))
	if !testing.expect(t, wait_cli_screen(id, "REMOTE_READY"), "session ready") do return
	guest, admin: Cli
	if !testing.expect(t, cli_conn(&guest) && cli_conn(&admin), "connected") do return
	defer { cli_close(&guest); cli_close(&admin) }
	scratch: proto.Contract_Scratch
	ids := [1]u32{id}
	c := proto.narrow_contract(false, false, false, ids[:], 0, true, &scratch)
	code, _ := _narrow_remote(&guest, c, "ssh:guest", true)
	if !testing.expect_value(t, code, proto.Fail_Code{}) do return
	seen := false
	for row in _client_rows(&admin) {
		if row.principal == "ssh:guest" {
			seen = true
			testing.expect(t, row.remote && !row.local, "the bridge's row is remote")
		}
	}
	testing.expect(t, seen, "the bridge has a client row")
	narrow, found := _find_audit("narrow", "ssh:guest")
	testing.expect(t, found && narrow.remote, "the narrow entry carries remote")
	body := _read_body(id)
	cli_send(&guest, proto.MSG_READ, body[:])
	f, ok := cli_answer(&guest, proto.MSG_TEXT, 3000)
	testing.expect(t, ok && f.kind == proto.MSG_FAIL && cli_fail_code(f.payload) == .Forbidden, "local-only expiry does not grant to Remote")
}

@(test)
test_narrow_without_remote_keeps_local_only_grants :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	id := view_attached(v, view_sh(v, "echo LOCAL_READY; /bin/sleep 100"))
	if !testing.expect(t, wait_cli_screen(id, "LOCAL_READY"), "session ready") do return
	guest, admin: Cli
	if !testing.expect(t, cli_conn(&guest) && cli_conn(&admin), "connected") do return
	defer { cli_close(&guest); cli_close(&admin) }
	scratch: proto.Contract_Scratch
	ids := [1]u32{id}
	c := proto.narrow_contract(false, false, false, ids[:], 0, true, &scratch)
	code, _ := _narrow_remote(&guest, c, "local:guest", false)
	if !testing.expect_value(t, code, proto.Fail_Code{}) do return
	seen := false
	for row in _client_rows(&admin) {
		if row.principal == "local:guest" do seen = !row.remote
	}
	testing.expect(t, seen, "a narrow without the flag stays Local")
	narrow, found := _find_audit("narrow", "local:guest")
	testing.expect(t, found && !narrow.remote, "the narrow entry carries remote=false")
	body := _read_body(id)
	cli_send(&guest, proto.MSG_READ, body[:])
	f, ok := cli_answer(&guest, proto.MSG_TEXT, 3000)
	testing.expect(t, ok && f.kind == proto.MSG_TEXT, "local-only expiry still grants to Local")
}

@(test)
test_remote_narrow_cannot_return_to_local :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	guest, admin: Cli
	if !testing.expect(t, cli_conn(&guest) && cli_conn(&admin), "connected") do return
	defer { cli_close(&guest); cli_close(&admin) }
	scratch: proto.Contract_Scratch
	c := proto.narrow_contract(true, false, true, nil, 0, true, &scratch)
	code, reason := _narrow_remote(&guest, c, "ssh:back", true)
	if !testing.expect_value(t, code, proto.Fail_Code{}) do return
	code, reason = _narrow_remote(&guest, c, "", false)
	testing.expect_value(t, code, proto.Fail_Code.Forbidden)
	testing.expect(t, strings.contains(reason, "cannot become local"), reason)
	deny, found := _find_audit("deny", "ssh:back")
	testing.expect(t, found && deny.kind == proto.MSG_NARROW, "the refusal is audited")
	testing.expect(t, strings.contains(deny.reason, "cannot become local"), deny.reason)
	rows := _client_rows(&admin)
	for row in rows {
		if row.principal == "ssh:back" do testing.expect(t, row.remote, "still Remote after the refused narrow")
	}
}
