package feature_session_core_tests

import "core:encoding/json"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import core ".."
import proto "../../../../packages/session_wire"
import rt "../../session_runtime"
import codec "../../../../packages/ipc/codec"

@(private = "file")
_read_audit_lines :: proc(allocator := context.temp_allocator) -> []string {
	buf: [512]u8
	path, perr := rt.log_path(buf[:], rt.AUDIT_LOG)
	if perr.kind != .None do return nil
	data, err := os.read_entire_file(path, allocator)
	if err != nil do return nil
	raw := string(data)
	lines := strings.split_lines(raw, allocator)
	out := make([dynamic]string, allocator)
	for l in lines {
		trimmed := strings.trim_space(l)
		if len(trimmed) > 0 do append(&out, trimmed)
	}
	return out[:]
}

@(private = "file")
_clients_query :: proc(conn: ^Cli) -> (rows: []proto.Client_Row, code: proto.Fail_Code) {
	cli_send(conn, proto.MSG_CLIENTS)
	f, ok := cli_answer(conn, proto.MSG_CLIENTS_RESULT, 3000)
	if !ok do return nil, .Timeout
	if f.kind == proto.MSG_FAIL do return nil, cli_fail_code(f.payload)
	r := codec.wire_reader(f.payload)
	rows = make([]proto.Client_Row, int(codec.wr_u32(&r)), context.temp_allocator)
	for &row in rows do row = proto.dec_client_row(&r)
	return
}

@test
test_G_L9_audit_deny_narrow_and_client_actions :: proc(t: ^testing.T) {
	before := len(_read_audit_lines()) // the log is shared by every test of the run
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")

	v := view_open()
	defer view_close(v)
	id := view_attached(v, view_sh(v, "echo READY; /bin/sleep 100"))

	guest, admin: Cli
	if !testing.expect(t, cli_conn(&guest) && cli_conn(&admin), "connected") do return
	defer { cli_close(&guest); cli_close(&admin) }

	// Narrow guest to observe only (id)
	scope := [1]u32{id}
	nb: [4096]u8
	cli_send(&guest, proto.MSG_NARROW, narrow_body(nb[:], false, false, false, scope[:]))
	fn, okn := cli_answer(&guest, proto.MSG_OK, 3000)
	testing.expect(t, okn && fn.kind == proto.MSG_OK, "narrow ok")

	// 1. Guest send -> Denied (G-L9)
	sb: [128]u8
	sw := codec.wire_writer(sb[:])
	proto.enc_send_req(&sw, {id = id, bytes = transmute([]u8)string("hi")})
	cli_send(&guest, proto.MSG_SEND, codec.wire_bytes_written(&sw))
	fs, oks := cli_answer(&guest, proto.MSG_FAIL, 3000)
	testing.expect(t, oks && fs.kind == proto.MSG_FAIL && cli_fail_code(fs.payload) == .Forbidden, "guest send is Forbidden")

	// 2. Owner-only request from guest (MSG_CLIENTS) -> Denied
	cli_send(&guest, proto.MSG_CLIENTS)
	fc, okc := cli_answer(&guest, proto.MSG_FAIL, 3000)
	testing.expect(t, okc && fc.kind == proto.MSG_FAIL && cli_fail_code(fc.payload) == .Forbidden, "guest clients is Forbidden")

	// 3. Narrow widening -> Denied
	cli_send(&guest, proto.MSG_NARROW, narrow_body(nb[:], true, false, true))
	fn2, okn2 := cli_answer(&guest, proto.MSG_FAIL, 3000)
	testing.expect(t, okn2 && fn2.kind == proto.MSG_FAIL && cli_fail_code(fn2.payload) == .Forbidden, "narrow widen is Forbidden")

	// Find guest client id from admin
	guest_id: u32
	rows, code := _clients_query(&admin)
	if testing.expect_value(t, code, proto.Fail_Code{}) {
		for row in rows do if row.role == .Cli && !row.control do guest_id = row.id
	}
	testing.expect(t, guest_id > 0, "guest id found")

	// 4. Detach guest
	db: [32]u8
	dw := codec.wire_writer(db[:])
	proto.enc_client_detach(&dw, {client = guest_id, session = id})
	cli_send(&admin, proto.MSG_CLIENT_DETACH, codec.wire_bytes_written(&dw))
	fd, okd := cli_answer(&admin, proto.MSG_OK, 3000)
	testing.expect(t, okd && fd.kind == proto.MSG_OK, "admin detach ok")

	// 5. Revoke guest
	kb := [4]u8{u8(guest_id), u8(guest_id >> 8), u8(guest_id >> 16), u8(guest_id >> 24)}
	cli_send(&admin, proto.MSG_CLIENT_REVOKE, kb[:])
	fr, okr := cli_answer(&admin, proto.MSG_OK, 3000)
	testing.expect(t, okr && fr.kind == proto.MSG_OK, "admin revoke ok")

	// 6. Kick guest
	cli_send(&admin, proto.MSG_CLIENT_KICK, kb[:])
	fk, okk := cli_answer(&admin, proto.MSG_OK, 3000)
	testing.expect(t, okk && fk.kind == proto.MSG_OK, "admin kick ok")

	// Verify audit entries
	all := _read_audit_lines()
	lines := all[min(before, len(all)):]
	testing.expect(t, len(lines) >= 7, "at least 7 audit lines expected")
	_verify_audit_entries(t, lines, id, guest_id)
}

@(private = "file")
_verify_audit_entries :: proc(t: ^testing.T, lines: []string, session_id, guest_id: u32) {
	saw_narrow, saw_deny_act, saw_deny_owner, saw_deny_widen := false, false, false, false
	saw_detach, saw_revoke, saw_kick := false, false, false

	for line in lines {
		entry: rt.Audit_Entry
		err := json.unmarshal(transmute([]u8)line, &entry, .JSON, context.temp_allocator)
		if !testing.expect(t, err == nil, "audit line is valid JSON") do continue

		switch entry.event {
		case "narrow":
			saw_narrow = true
		case "deny":
			if entry.class == "act" && entry.session == session_id {
				saw_deny_act = true
				testing.expect_value(t, entry.kind, proto.MSG_SEND)
			} else if entry.kind == proto.MSG_CLIENTS {
				saw_deny_owner = true
				testing.expect_value(t, entry.reason, "this request is reserved for the local owner")
			} else if entry.kind == proto.MSG_NARROW {
				saw_deny_widen = true
				testing.expect_value(t, entry.reason, "a client may only narrow its grant")
			}
		case "detach":
			if entry.target == guest_id do saw_detach = true
		case "revoke":
			if entry.target == guest_id do saw_revoke = true
		case "kick":
			if entry.target == guest_id do saw_kick = true
		}
	}

	testing.expect(t, saw_narrow, "saw narrow event")
	testing.expect(t, saw_deny_act, "saw deny act event")
	testing.expect(t, saw_deny_owner, "saw deny owner event")
	testing.expect(t, saw_deny_widen, "saw deny widen event")
	testing.expect(t, saw_detach, "saw detach event")
	testing.expect(t, saw_revoke, "saw revoke event")
	testing.expect(t, saw_kick, "saw kick event")
}

// AUDIT_TEST_UNIX_MS: the wall clock the audit test runs at.
@(private = "file")
AUDIT_TEST_UNIX_MS :: 1_765_000_000_000

@test
test_G_L9_audit_json_escaping_and_rotation :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")

	buf: [512]u8
	path, perr := rt.log_path(buf[:], rt.AUDIT_LOG)
	buf1: [512]u8
	path1, perr1 := rt.log_path(buf1[:], rt.AUDIT_LOG_OLD)
	if !testing.expect(t, perr.kind == .None && perr1.kind == .None, "audit log paths") do return

	// The audit stamps an entry with the core's clock, which this test sets.
	c := core.core_new()
	defer core.core_destroy(c)
	c.clock = {unix_ns = AUDIT_TEST_UNIX_MS * i64(time.Millisecond)}

	// Test special chars in principal
	special_princ := "weird\"user\\with\ttabs\nand\x1b[31m"
	core.core_audit(c, {
		event = "deny",
		client = 42,
		principal = special_princ,
		kind = proto.MSG_SEND,
		reason = "some \"reason\" with \\ backslash",
	})

	lines := _read_audit_lines()
	testing.expect(t, len(lines) > 0, "audit line written")
	if len(lines) > 0 {
		last := lines[len(lines) - 1]
		entry: rt.Audit_Entry
		err := json.unmarshal(transmute([]u8)last, &entry, .JSON, context.temp_allocator)
		testing.expect(t, err == nil, "unmarshalled json with special chars successfully")
		testing.expect_value(t, entry.principal, special_princ)
		testing.expect_value(t, entry.reason, "some \"reason\" with \\ backslash")
		testing.expect_value(t, entry.ts, AUDIT_TEST_UNIX_MS)
	}

	// Test rotation
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	fd := posix.open(cpath, {.WRONLY, .CREAT, .TRUNC}, posix.mode_t{.IRUSR, .IWUSR})
	if testing.expect(t, fd != -1, "open for padding ok") {
		padding := make([]u8, 64 * 1024, context.temp_allocator)
		for _ in 0..<17 { // 17 * 64K > 1 MiB
			_ = posix.write(fd, raw_data(padding), uint(len(padding)))
		}
		posix.close(fd)
	}

	// Next audit write triggers rotation
	core.core_audit(c, {event = "deny", client = 99, principal = "after-rotation", kind = 1})

	cpath1 := strings.clone_to_cstring(path1, context.temp_allocator)
	testing.expect(t, posix.access(cpath1, {}) == .OK, "audit.jsonl.1 exists after rotation")

	st0: posix.stat_t
	if testing.expect(t, posix.stat(cpath, &st0) == .OK, "audit.jsonl exists after rotation") {
		testing.expect(t, st0.st_size < 1024 * 1024, "new audit.jsonl is small")
	}
}
