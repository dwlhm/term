package feature_session_core_tests

// `termctl new --notify <id>` asks the core to type one safety-net line into
// another session's PTY when the child exits or blocks. These tests drive the
// real holder/core/CLI tiers and read the target's screen.

import "core:fmt"
import "core:testing"
import api "../../session_api"
import session "../../session"
import proto "../../../../packages/session_wire"
import ipc "../../../../packages/ipc"
import codec "../../../../packages/ipc/codec"

@(private = "file")
_new_parent :: proc(t: ^testing.T) -> (tiers: ^Tiers, v: ^View, s: ^session.Terminal_Session, id: u32, ok: bool) {
	tiers = tiers_start()
	v = view_open()
	if v == nil do return
	s = view_sh(v, "/bin/sleep 100")
	id = view_attached(v, s)
	if id != 0 do view_pump(v, 100)
	ok = id != 0
	return
}

@(private = "file")
_close_parent :: proc(tiers: ^Tiers, v: ^View) {
	view_close(v)
	_ = tiers_stop(tiers)
}

@(private = "file")
_spawn_child :: proc(conn: ^ipc.Client, name, script: string, notify: u32) -> (u32, ipc.Error) {
	spec := proto.Spawn_Msg{name = name, argc = 3, cwd = "/tmp", size = {cols = 80, rows = 24}}
	spec.argv[0], spec.argv[1], spec.argv[2] = "/bin/sh", "-c", script
	return api.api_new(conn, &spec, notify = notify)
}

@(private = "file")
_conn :: proc(t: ^testing.T) -> (cli: Cli, ok: bool) {
	ok = cli_conn(&cli)
	if !ok do testing.expect(t, ok, "cli connected")
	return
}

@(test)
test_notify_reports_exit_once :: proc(t: ^testing.T) {
	tiers, v, s, parent, ok := _new_parent(t)
	if !testing.expect(t, ok, "parent session") do return
	defer _close_parent(tiers, v)

	conn, connected := _conn(t)
	if !connected do return
	defer cli_close(&conn)

	child, err := _spawn_child(&conn.c, "kid", "exit 7", parent)
	if !testing.expect(t, err.kind == .None, "child created") do return
	want := fmt.tprintf("[term] session %d kid exited 7", child)
	testing.expectf(t, view_wait_screen(v, s, want, 5000), "parent saw %q", want)
	view_pump(v, 300)
	testing.expectf(t, _count(screen_text(s), want) == 1, "exactly one exit line, got %d", _count(screen_text(s), want))
}

@(test)
test_notify_reports_blocked_once :: proc(t: ^testing.T) {
	tiers, v, s, parent, ok := _new_parent(t)
	if !testing.expect(t, ok, "parent session") do return
	defer _close_parent(tiers, v)

	conn, connected := _conn(t)
	if !connected do return
	defer cli_close(&conn)

	script := "printf '\\033]7501;state=blocked\\007\\033]7501;state=blocked\\007'; /bin/sleep 100"
	child, err := _spawn_child(&conn.c, "stuck", script, parent)
	if !testing.expect(t, err.kind == .None, "child created") do return
	want := fmt.tprintf("[term] session %d stuck is blocked", child)
	testing.expectf(t, view_wait_screen(v, s, want, 5000), "parent saw %q", want)
	view_pump(v, 300)
	testing.expectf(t, _count(screen_text(s), "is blocked") == 1, "exactly one blocked line, got %d", _count(screen_text(s), "is blocked"))
}

@(test)
test_notify_reports_idle_after_work :: proc(t: ^testing.T) {
	tiers, v, s, parent, ok := _new_parent(t)
	if !testing.expect(t, ok, "parent session") do return
	defer _close_parent(tiers, v)

	conn, connected := _conn(t)
	if !connected do return
	defer cli_close(&conn)

	// The first idle (agent start) is silent; idle after working is reported.
	// exec + a pause: the reports must come from a foreground program the core
	// already knows is not the shell, or they are dropped.
	script := `exec /usr/bin/perl -e '$|=1; select(undef,undef,undef,1.5); for my $s ("idle","working","idle") { print "\e]7501;state=$s\a"; select(undef,undef,undef,0.3) } sleep 100'`
	child, err := _spawn_child(&conn.c, "agent", script, parent)
	if !testing.expect(t, err.kind == .None, "child created") do return
	want := fmt.tprintf("[term] session %d agent is idle", child)
	testing.expectf(t, view_wait_screen(v, s, want, 15000), "parent saw %q", want)
	view_pump(v, 1000) // past the last report, so a second line would show
	got := _count(screen_text(s), "is idle")
	testing.expectf(t, got == 1, "exactly one idle line, got %d", got)
	_ = cli_kill(child)
}

@(test)
test_notify_missing_target_is_refused :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")

	conn, connected := _conn(t)
	if !connected do return
	defer cli_close(&conn)

	// Session ids only grow: a missing target could be a session the owner
	// creates later, so CREATE refuses it instead of skipping the grant check.
	_, err := _spawn_child(&conn.c, "orphan", "exit 3", 999_999)
	testing.expect_value(t, err.code, u8(proto.Fail_Code.Not_Found))
}

@(test)
test_notify_line_keeps_the_name_inert :: proc(t: ^testing.T) {
	tiers, v, s, parent, ok := _new_parent(t)
	if !testing.expect(t, ok, "parent session") do return
	defer _close_parent(tiers, v)

	conn, connected := _conn(t)
	if !connected do return
	defer cli_close(&conn)

	child, err := _spawn_child(&conn.c, "a$(touch x);b", "exit 1", parent)
	if !testing.expect(t, err.kind == .None, "child created") do return
	want := fmt.tprintf("[term] session %d a__touch_x__b exited 1", child)
	testing.expectf(t, view_wait_screen(v, s, want, 5000), "parent saw %q", want)
}

@(test)
test_notify_needs_act_permission :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")

	conn, connected := _conn(t)
	if !connected do return
	defer cli_close(&conn)

	parent, err := _spawn_child(&conn.c, "lead", "/bin/sleep 100", 0)
	if !testing.expect(t, err.kind == .None, "parent created") do return
	defer { _ = cli_kill(parent) }

	scratch: proto.Contract_Scratch
	c := proto.narrow_contract(false, true, true, nil, 0, false, &scratch)
	b: [4096]u8
	w := codec.wire_writer(b[:])
	proto.enc_narrow(&w, {contract = c})
	cli_send(&conn, proto.MSG_NARROW, codec.wire_bytes_written(&w))
	f, got := cli_answer(&conn, proto.MSG_OK, 3000)
	if !testing.expect(t, got && f.kind == proto.MSG_OK, "narrowed to observe only") do return

	_, err = _spawn_child(&conn.c, "guest", "/bin/true", parent)
	testing.expect_value(t, err.code, u8(proto.Fail_Code.Forbidden))
}

@(private = "file")
_count :: proc(haystack, needle: string) -> int {
	n := 0
	for i := 0; i + len(needle) <= len(haystack); i += 1 {
		if haystack[i:i + len(needle)] == needle do n += 1
	}
	return n
}
