package feature_session_core_tests

// Speaking for a session (a TELL's from, a claim's worker) is being in it:
// the connection's process runs inside that session's program, or the
// connection has control of it. Sight of a session (observe) is not enough,
// and an agent inside its own session needs no control of it.

import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:testing"
import proto "../../session_proto"
import ipc "../../../../packages/ipc"

@(private = "file")
EXP_U :: proto.Expiry_Field{use_limit = .Unlimited}

@(private = "file")
NONE_S :: proto.Entry(proto.Sess_Rule){omitted = true}

@(private = "file")
_entry :: proc(ids: ^[2]proto.Session_Target, a, b: u32, n: int) -> proto.Entry(proto.Sess_Rule) {
	ids[0], ids[1] = {id = a}, {id = b}
	return {rule = {sessions = {targets = ids[:n]}, expiry = EXP_U}}
}

@(private = "file")
_narrow_bytes :: proc(buf: []u8, k: proto.Contract, principal: string) -> []u8 {
	w := ipc.wire_writer(buf)
	proto.enc_narrow(&w, {contract = k, principal = principal})
	return ipc.wire_bytes_written(&w)
}

@(private = "file")
_tell_bytes :: proc(buf: []u8, m: proto.Queue_Tell_Request) -> []u8 {
	w := ipc.wire_writer(buf)
	proto.enc_queue_tell_req(&w, m)
	return ipc.wire_bytes_written(&w)
}

// _ask: one request on conn; 0 = answered with want, else the FAIL code.
@(private = "file")
_ask :: proc(conn: ^Cli, kind, want: u8, body: []u8) -> proto.Fail_Code {
	cli_send(conn, kind, body)
	f, ok := cli_answer(conn, want, 3000)
	if !ok do return .Timeout
	return {} if f.kind == want else cli_fail_code(f.payload)
}

// Two sessions: s holds the queue, x is the one spoken for.
@(private = "file")
Two :: struct {
	tiers: ^Tiers,
	view:  ^View,
	s, x:  u32,
}

@(private = "file")
_watcher :: proc(lists: ^[3][2]proto.Session_Target, two: Two, act_on_x: bool) -> proto.Contract {
	k := proto.Contract{spawn = {omitted = true}, observe = _entry(&lists[0], two.s, two.x, 2), act = NONE_S, kill = NONE_S, shape = NONE_S, message = _entry(&lists[1], two.s, 0, 1)}
	if act_on_x do k.act = _entry(&lists[2], two.x, 0, 1)
	return k
}

@(test)
test_observing_a_session_is_not_speaking_for_it :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	two := Two{tiers = tiers, view = v}
	two.s = view_attached(v, view_sh(v, "echo QUEUE; /bin/sleep 100"))
	two.x = view_attached(v, view_sh(v, "echo OTHER; /bin/sleep 100"))
	if !testing.expect(t, wait_cli_screen(two.s, "QUEUE") && wait_cli_screen(two.x, "OTHER"), "two sessions") do return
	b, tb: [4096]u8
	lists: [3][2]proto.Session_Target
	spoof: Cli
	if !testing.expect(t, cli_conn(&spoof), "connected") do return
	defer cli_close(&spoof)
	testing.expect_value(t, _ask(&spoof, proto.MSG_NARROW, proto.MSG_OK, _narrow_bytes(b[:], _watcher(&lists, two, false), "test:spoof")), proto.Fail_Code{})
	testing.expect_value(t, _ask(&spoof, proto.MSG_TELL, proto.MSG_TELL_RESULT, _tell_bytes(tb[:], {session = two.s, from = two.x, action = .Create, text = "as x"})), proto.Fail_Code.Forbidden)
	testing.expect_value(t, _ask(&spoof, proto.MSG_TELL, proto.MSG_TELL_RESULT, _tell_bytes(tb[:], {session = two.s, action = .Create, text = "as itself"})), proto.Fail_Code{})

	boss: Cli
	if !testing.expect(t, cli_conn(&boss), "connected") do return
	defer cli_close(&boss)
	lists2: [3][2]proto.Session_Target
	testing.expect_value(t, _ask(&boss, proto.MSG_NARROW, proto.MSG_OK, _narrow_bytes(b[:], _watcher(&lists2, two, true), "test:boss")), proto.Fail_Code{})
	testing.expect_value(t, _ask(&boss, proto.MSG_TELL, proto.MSG_TELL_RESULT, _tell_bytes(tb[:], {session = two.s, from = two.x, action = .Create, text = "x, controlled"})), proto.Fail_Code{})
}

// An agent runs inside x (here: a probe x's shell started) with sight of x
// and no control of it, and tells s as x.
@(test)
test_an_agent_inside_a_session_speaks_for_it :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	two := Two{tiers = tiers, view = v}
	two.s = view_attached(v, view_sh(v, "echo QUEUE; /bin/sleep 100"))
	cwd, _ := os.get_working_directory(context.temp_allocator)
	sock := fmt.tprintf("%s/%s", tiers.dir, proto.CORE_SOCKET)
	two.x = view_attached(v, view_sh(v, fmt.tprintf("exec python3 -I %s/scripts/stress/guest_probe.py %s", cwd, sock), 200, 24))
	if !testing.expect(t, wait_cli_screen(two.s, "QUEUE") && wait_cli_screen(two.x, "ready"), "a queue and a probe inside x") do return
	owner: Cli
	if !testing.expect(t, cli_conn(&owner), "the owner types into x") do return
	defer cli_close(&owner)
	ch, attached := cli_attach_channel(&owner, two.x)
	if !testing.expect(t, attached, "attached to x") do return
	b, tb: [4096]u8
	lists: [3][2]proto.Session_Target
	narrow := _narrow_bytes(b[:], _watcher(&lists, two, false), "test:agent")
	cli_type(&owner, ch, "connect\r")
	cli_type(&owner, ch, fmt.tprintf("raw %d %s\r", proto.MSG_NARROW, string(hex.encode(narrow, context.temp_allocator))))
	if !testing.expect(t, wait_cli_screen(two.x, fmt.tprintf("ok %d", proto.MSG_OK)), "the agent narrowed to sight of x and message on s") do return
	tell := _tell_bytes(tb[:], {session = two.s, from = two.x, action = .Create, text = "from inside x"})
	cli_type(&owner, ch, fmt.tprintf("raw %d %s\r", proto.MSG_TELL, string(hex.encode(tell, context.temp_allocator))))
	testing.expect(t, wait_cli_screen(two.x, fmt.tprintf("ok %d", proto.MSG_TELL_RESULT)), "it tells s as x, the session it runs in")
}
