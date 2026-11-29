package term

// The layout forced command: the guest cannot choose its principal, spawn goes
// through a narrowed core before ctl.sock, and a grant without spawn is denied
// before any tab request leaves the bridge.

import "core:fmt"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"

import program "../../features/program"
import proto "../../features/session_proto"
import plat_ipc "../../platform/ipc"

@(private = "file")
layout_data: rawptr

Layout_Capture :: struct {
	lines:   [8]string,
	sends:   int,
	name:    string,
	contract: proto.Contract,
	spawned: int,
	id:      u32,
	events:  [8]string,
	event_n: int,
	reply:   string,
	send_err: plat_ipc.Error,
}

@(private = "file")
_fake_layout_send :: proc(line: string, buf: []u8) -> (reply: string, err: plat_ipc.Error) {
	_ = buf
	cap := cast(^Layout_Capture)layout_data
	if cap.sends < len(cap.lines) do cap.lines[cap.sends] = line
	cap.sends += 1
	cap.events[cap.event_n] = "send"
	cap.event_n += 1
	return cap.reply, cap.send_err
}

@(private = "file")
_fake_layout_create :: proc(name: string, contract: proto.Contract, spec: ^proto.Spawn_Msg, data: rawptr) -> (id: u32, err: plat_ipc.Error) {
	_ = spec
	cap := cast(^Layout_Capture)data
	cap.name, cap.contract = name, contract
	cap.spawned += 1
	cap.events[cap.event_n] = "create"
	cap.event_n += 1
	return cap.id, {}
}

@(private = "file")
_layout_contract :: proc(specs: []string) -> proto.Contract {
	src := grant_source(specs, "8h", 0, false)
	res := program.contract_eval(src, "@layout-test", context.temp_allocator)
	if !res.ok do return {}
	return res.contract
}

@(private = "file")
_layout_run :: proc(input: string, contract: proto.Contract, send: Guest_Layout_Send, create: Guest_Layout_Create, data: rawptr) -> (code: int, out: string) {
	pin: [2]posix.FD
	outp: [2]posix.FD
	if posix.pipe(&pin) != .OK || posix.pipe(&outp) != .OK do return -1, ""
	layout_data = data
	_ = transport_write_all(pin[1], transmute([]u8)input)
	posix.close(pin[1])
	saved_in, saved_out := posix.dup(0), posix.dup(1)
	posix.dup2(pin[0], 0)
	posix.dup2(outp[1], 1)
	code = app_cli_guest_layout_with("g", contract, send, create, data)
	posix.dup2(saved_in, 0)
	posix.dup2(saved_out, 1)
	posix.close(saved_in)
	posix.close(saved_out)
	posix.close(pin[0])
	posix.close(outp[1])
	defer posix.close(outp[0])
	b := strings.builder_make(context.temp_allocator)
	buf: [1024]u8
	for {
		n := posix.read(outp[0], raw_data(buf[:]), len(buf))
		if n < 0 && posix.errno() == .EINTR do continue
		if n <= 0 do break
		strings.write_string(&b, string(buf[:n]))
	}
	return code, strings.to_string(b)
}

@(test)
test_guest_layout_rejects_verbs_outside_group_and_tab :: proc(t: ^testing.T) {
	testing.expect(t, app_cli_guest_bridge_wanted({"g", "--layout"}), "the second forced command")
	bad := [][]string{{"g", "extra"}, {"g", "--layout", "x"}, {"g", "--help"}}
	for line in bad do testing.expectf(t, !app_cli_guest_bridge_wanted(line), "%v", line)
	cap := Layout_Capture{}
	code, out := _layout_run("view ls\npane close 1\n", _layout_contract({"observe:sessions=any"}), _fake_layout_send, _fake_layout_create, &cap)
	testing.expect_value(t, code, 5)
	testing.expect_value(t, cap.sends, 0)
	testing.expect(t, strings.contains(out, "err forbidden"), out)
	testing.expect(t, strings.contains(out, CONTROL_GUEST_FORBIDDEN), out)
}

@(test)
test_guest_layout_never_accepts_a_principal_from_stdin :: proc(t: ^testing.T) {
	cap := Layout_Capture{reply = "ok\n"}
	code, out := _layout_run("as=owner group new\n", _layout_contract({"observe:sessions=any"}), _fake_layout_send, _fake_layout_create, &cap)
	testing.expect_value(t, code, 1)
	testing.expect_value(t, cap.sends, 0)
	testing.expect(t, strings.contains(out, "the forced command names the principal"), out)
}

@(test)
test_guest_layout_spawns_as_the_named_principal_before_the_tab :: proc(t: ^testing.T) {
	cap := Layout_Capture{id = 42, reply = "ok\n7\n"}
	contract := _layout_contract({"spawn:max=2", "observe:sessions=any"})
	code, out := _layout_run("tab new -- sh\n", contract, _fake_layout_send, _fake_layout_create, &cap)
	testing.expect_value(t, code, 0)
	testing.expect_value(t, cap.spawned, 1)
	testing.expect_value(t, cap.name, "g")
	testing.expect(t, !cap.contract.spawn.omitted, "the grant reaches the narrowed core")
	testing.expect_value(t, cap.events[0], "create")
	testing.expect_value(t, cap.events[1], "send")
	testing.expect_value(t, cap.lines[0], "as=g tab new --session 42")
	testing.expect(t, strings.contains(out, "42"), out)
}

@(test)
test_guest_layout_without_spawn_is_forbidden_before_any_tab :: proc(t: ^testing.T) {
	cap := Layout_Capture{id = 42, reply = "ok\n"}
	code, out := _layout_run("tab new -- sh\n", _layout_contract({"observe:sessions=any"}), _fake_layout_send, _fake_layout_create, &cap)
	testing.expect_value(t, code, 5)
	testing.expect_value(t, cap.spawned, 0)
	testing.expect_value(t, cap.sends, 0)
	testing.expect(t, strings.contains(out, "err forbidden this client may not spawn"), out)
}

@(test)
test_guest_layout_keeps_the_session_when_the_app_is_unreachable :: proc(t: ^testing.T) {
	cap := Layout_Capture{id = 77, reply = "ok\n", send_err = {kind = .No_Server}}
	contract := _layout_contract({"spawn:max=2", "observe:sessions=any"})
	code, out := _layout_run("tab new -- sh\n", contract, _fake_layout_send, _fake_layout_create, &cap)
	testing.expect_value(t, code, 2)
	testing.expect_value(t, cap.spawned, 1)
	testing.expect(t, strings.contains(out, fmt.tprintf("%d\n", cap.id)), out)
	testing.expect(t, strings.contains(out, "err gui_unavailable"), out)
}

@(test)
test_guest_layout_help_shows_both_forced_commands :: proc(t: ^testing.T) {
	code, out := _layout_run("", _layout_contract({"observe:sessions=any"}), _fake_layout_send, _fake_layout_create, &Layout_Capture{})
	testing.expect_value(t, code, 0)
	testing.expect_value(t, out, "")
	testing.expect(t, strings.contains(GUEST_BRIDGE_USAGE, "--layout"), "usage names the layout key")
	testing.expect(t, strings.contains(GUEST_BRIDGE_USAGE, "termctl guest <g>"), GUEST_BRIDGE_USAGE)
}
