package feature_session_core_tests

// NARROW carries a contract (D15, D21): the core keeps it only when it is
// within what the connection has left; a widening is Forbidden, audited once,
// and leaves the connection as it was. Durations count from the narrow, so a
// later narrow is checked against what is left of the first, never its start.

import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import proto "../../session_proto"
import ipc "../../../platform/ipc"

Widening :: enum { Omitted_To_Present, List_To_Any, Once_To_Unlimited, Longer_Duration }

@(private = "file")
_TARGET := [1]proto.Session_Target{{id = 1}}

// _contract: every class present over session 1, unlimited uses, 30s; class
// cls is the one that differs: narrow (wide = false) or widened by how.
@(private = "file")
_contract :: proc(cls: proto.Grant_Class, how: Widening, wide: bool) -> (c: proto.Contract) {
	exp := proto.Expiry_Field{use_limit = .Unlimited, duration = 30 * time.Second, local_only = true}
	rule := proto.Sess_Rule{sessions = {kind = .List, targets = _TARGET[:]}, expiry = exp}
	c.spawn = {rule = {max = {present = true, limit = 5}, expiry = exp}}
	c.observe, c.act, c.kill, c.shape, c.message = {rule = rule}, {rule = rule}, {rule = rule}, {rule = rule}, {rule = rule}
	e := &c.spawn.rule.expiry
	r := &c.observe.rule
	switch cls {
	case .Spawn:
	case .Observe: r = &c.observe.rule
	case .Act:     r = &c.act.rule
	case .Kill:    r = &c.kill.rule
	case .Shape:   r = &c.shape.rule
	case .Message: r = &c.message.rule
	}
	if cls != .Spawn do e = &r.expiry
	switch how {
	case .Omitted_To_Present:
		if !wide do _omit(&c, cls)
	case .List_To_Any:
		if cls == .Spawn {
			c.spawn.rule.max.limit = 6 if wide else 5
		} else if wide {
			r.sessions = {kind = .Any}
		}
	case .Once_To_Unlimited:
		if !wide do e.use_limit = .Once
	case .Longer_Duration:
		e.duration = 20 * time.Second if wide else 10 * time.Second
	}
	return
}

@(private = "file")
_omit :: proc(c: ^proto.Contract, cls: proto.Grant_Class) {
	switch cls {
	case .Spawn:   c.spawn = {omitted = true}
	case .Observe: c.observe = {omitted = true}
	case .Act:     c.act = {omitted = true}
	case .Kill:    c.kill = {omitted = true}
	case .Shape:   c.shape = {omitted = true}
	case .Message: c.message = {omitted = true}
	}
}

@(private = "file")
_send :: proc(conn: ^Cli, c: proto.Contract) -> proto.Fail_Code {
	b: [4096]u8
	w := ipc.wire_writer(b[:])
	proto.enc_narrow(&w, {contract = c})
	cli_send(conn, proto.MSG_NARROW, ipc.wire_bytes_written(&w))
	f, ok := cli_answer(conn, proto.MSG_OK, 3000)
	if !ok do return .Timeout
	return {} if f.kind == proto.MSG_OK else cli_fail_code(f.payload)
}

@(private = "file")
_denied_narrows :: proc() -> (n: int) {
	buf: [512]u8
	data, err := os.read_entire_file(proto.log_path(buf[:], proto.AUDIT_LOG), context.temp_allocator)
	if err != nil do return 0
	for line in strings.split_lines(string(data), context.temp_allocator) {
		if strings.contains(line, `"event":"deny"`) && strings.contains(line, `"kind":116`) do n += 1
	}
	return
}

@(test)
test_narrow_contract_widening_is_forbidden_and_audited_once :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	for cls in proto.Grant_Class do for how in Widening {
		conn: Cli
		if !testing.expect(t, cli_conn(&conn), "connected") do return
		before := _denied_narrows()
		testing.expect_value(t, _send(&conn, _contract(cls, how, false)), proto.Fail_Code{})
		testing.expect_value(t, _send(&conn, _contract(cls, how, true)), proto.Fail_Code.Forbidden)
		testing.expectf(t, _denied_narrows() == before + 1, "%v %v: one deny line, got %d", cls, how, _denied_narrows() - before)
		cli_close(&conn)
	}
}

@(test)
test_narrow_contract_then_requests_outside_are_forbidden :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	a := view_attached(v, view_sh(v, "echo SESSION_A; /bin/sleep 100"))
	b := view_attached(v, view_sh(v, "echo SESSION_B; /bin/sleep 100"))
	if !testing.expect(t, wait_cli_screen(a, "SESSION_A") && wait_cli_screen(b, "SESSION_B"), "two sessions") do return
	conn: Cli
	if !testing.expect(t, cli_conn(&conn), "connected") do return
	defer cli_close(&conn)
	targets := [1]proto.Session_Target{{id = a}}
	exp := proto.Expiry_Field{use_limit = .Unlimited, local_only = true}
	c: proto.Contract
	c.spawn, c.act, c.kill, c.shape, c.message = {omitted = true}, {omitted = true}, {omitted = true}, {omitted = true}, {omitted = true}
	c.observe = {rule = {sessions = {kind = .List, targets = targets[:]}, expiry = exp}}
	testing.expect_value(t, _send(&conn, c), proto.Fail_Code{})
	body := [8]u8{0 = u8(b), 1 = u8(b >> 8), 2 = u8(b >> 16), 3 = u8(b >> 24)}
	cli_send(&conn, proto.MSG_READ, body[:])
	f, ok := cli_answer(&conn, proto.MSG_TEXT, 3000)
	testing.expect(t, ok && f.kind == proto.MSG_FAIL && cli_fail_code(f.payload) == .Forbidden, "READ of B is Forbidden")
	body = {0 = u8(a), 1 = u8(a >> 8), 2 = u8(a >> 16), 3 = u8(a >> 24)}
	cli_send(&conn, proto.MSG_READ, body[:])
	f, ok = cli_answer(&conn, proto.MSG_TEXT, 3000)
	testing.expect(t, ok && f.kind == proto.MSG_TEXT, "READ of A is allowed")
}

@(test)
test_narrow_contract_expiry_counts_what_is_left :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	conn: Cli
	if !testing.expect(t, cli_conn(&conn), "connected") do return
	defer cli_close(&conn)
	scratch: proto.Contract_Scratch
	_for :: proc(d: time.Duration, s: ^proto.Contract_Scratch) -> proto.Contract {
		return proto.narrow_contract(true, false, true, nil, d, false, s)
	}
	testing.expect_value(t, _send(&conn, _for(3 * time.Second, &scratch)), proto.Fail_Code{})
	time.sleep(1100 * time.Millisecond)
	testing.expect_value(t, _send(&conn, _for(4 * time.Second, &scratch)), proto.Fail_Code.Forbidden) // start + 1s
	testing.expect_value(t, _send(&conn, _for(3 * time.Second, &scratch)), proto.Fail_Code.Forbidden) // the start, not what is left
	testing.expect_value(t, _send(&conn, _for(0, &scratch)), proto.Fail_Code.Forbidden)               // never
	testing.expect_value(t, _send(&conn, _for(time.Second, &scratch)), proto.Fail_Code{})
}
