package term

// W4-6: the grant name is chosen by the owner's forced command, never by the
// guest's SSH_ORIGINAL_COMMAND. Config dirs and the core stay in a temp dir.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import proto "../../features/session_proto"

Bridge_Capture :: struct {
	name:  string,
	m:     proto.Narrow_Request,
	calls: int,
}

@(private = "file")
_fake_bridge_connect :: proc(name: string, m: proto.Narrow_Request, data: rawptr) -> (posix.FD, int) {
	cap := cast(^Bridge_Capture)data
	cap.name, cap.m = name, m
	cap.calls += 1
	p: [2]posix.FD
	if posix.pipe(&p) != .OK do return -1, 1
	posix.close(p[1]) // the bridge sees EOF on its link and returns at once
	return p[0], 0
}

@(private = "file")
_bridge_run :: proc(args: []string, connect: Guest_Bridge_Connect, data: rawptr) -> int {
	p: [2]posix.FD
	if posix.pipe(&p) != .OK do return -1
	posix.close(p[1])
	saved := posix.dup(0)
	defer posix.close(saved)
	posix.dup2(p[0], 0)
	code := app_cli_guest_bridge_with(args, connect, data)
	posix.dup2(saved, 0)
	posix.close(p[0])
	return code
}

@(private = "file")
_bridge_write :: proc(name, src: string) -> bool {
	path, ok := grant_path(name)
	return ok && grant_write(path, src)
}

@(private = "file")
_bridge_restore_env :: proc(old: string, had: bool) {
	if had do os.set_env("SSH_ORIGINAL_COMMAND", old)
	else do os.unset_env("SSH_ORIGINAL_COMMAND")
}

@(test)
test_guest_bridge_routes_only_a_bare_name :: proc(t: ^testing.T) {
	testing.expect(t, app_cli_guest_bridge_wanted({"laptop-b"}))
	bad := [][]string{{"--", "sh"}, {"--as", "x", "--", "sh"}, {"g", "extra"}, {"--"}, {}, {"--help"}}
	for args in bad do testing.expectf(t, !app_cli_guest_bridge_wanted(args), "%v", args)
}

@(test)
test_guest_bridge_missing_grant_exits_one :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	testing.expect_value(t, app_cli_guest_bridge({"absent"}), 1)
}

@(test)
test_guest_bridge_expired_grant_exits_five :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	past := time.to_unix_nanoseconds(time.now()) - i64(time.Hour)
	testing.expect(t, _bridge_write("short", grant_source({"observe:sessions=any"}, "1s", past, false)))
	cap := Bridge_Capture{}
	testing.expect_value(t, _bridge_run({"short"}, _fake_bridge_connect, &cap), 5)
	testing.expect_value(t, cap.calls, 0)
}

@(test)
test_guest_bridge_broken_grant_exits_two :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	testing.expect(t, _bridge_write("broken", "return term.contract { allow = {"))
	cap := Bridge_Capture{}
	testing.expect_value(t, _bridge_run({"broken"}, _fake_bridge_connect, &cap), 2)
	testing.expect_value(t, cap.calls, 0)
}

@(test)
test_guest_bridge_narrows_argv_name_not_ssh_original_command :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	future := time.to_unix_nanoseconds(time.now()) + i64(time.Hour)
	testing.expect(t, _bridge_write("laptop-b", grant_source({"observe:sessions=any"}, "1h", future, false)))
	old := os.get_env("SSH_ORIGINAL_COMMAND", context.temp_allocator)
	had := len(old) > 0
	os.set_env("SSH_ORIGINAL_COMMAND", "termctl guest root")
	defer _bridge_restore_env(old, had)
	cap := Bridge_Capture{}
	testing.expect_value(t, _bridge_run({"laptop-b"}, _fake_bridge_connect, &cap), 0)
	testing.expect_value(t, cap.calls, 1)
	testing.expect_value(t, cap.name, "laptop-b")
	testing.expect_value(t, cap.m.principal, "laptop-b")
	testing.expect(t, cap.m.remote, "an inbound bridge asks for a Remote connection")
	testing.expect(t, !cap.m.contract.observe.omitted, "observe comes from the grant file")
	testing.expect(t, cap.m.contract.act.omitted, "act is not in the grant file")
	testing.expect(t, !cap.m.contract.observe.rule.expiry.local_only, "a loaded grant is not forced local_only")
}

@(test)
test_guest_bridge_forbids_a_request_outside_the_grant :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	testing.expect(t, _bridge_write("observer", grant_source({"observe:sessions=any"}, "never", 0, true)))
	res, expired := grant_load(_grant_test_path("observer"))
	if !testing.expect(t, res.ok && !expired, res.err) do return
	obs := proto.Guest_Req{cls = .Observe, now = 0}
	act := proto.Guest_Req{cls = .Act, target_own = true, now = 0}
	testing.expect(t, proto.contract_allows(res.contract, obs, .Local), "observe allowed")
	testing.expect(t, !proto.contract_allows(res.contract, act, .Local), "act forbidden")
}

@(test)
test_guest_bridge_no_core_exits_one_without_starting_one :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	testing.expect(t, _bridge_write("idle", grant_source({"observe:sessions=any"}, "never", 0, true)))
	testing.expect_value(t, app_cli_guest_bridge({"idle"}), 1)
	testing.expect(t, !os.exists(fmt.tprintf("%s/core.sock", e.base)), "no core was started")
}

@(test)
test_guest_bridge_help_names_the_forced_command_recipe :: proc(t: ^testing.T) {
	code, out := _grant_capture(posix.FD(1), _bridge_help_capture, nil)
	testing.expect_value(t, code, 0)
	testing.expect(t, strings.contains(out, "SSH_ORIGINAL_COMMAND"), out)
	testing.expect(t, strings.contains(out, `command="termctl guest <g>"`), out)
	testing.expect(t, strings.contains(out, "no-agent-forwarding"), out)
}

@(private = "file")
_bridge_help_capture :: proc(data: rawptr) -> int {
	_ = data
	return app_cli_guest_bridge({"--help"})
}

@(test)
test_grant_load_gives_a_remote_exactly_the_grant :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	soon := time.to_unix_nanoseconds(time.now()) + i64(10 * time.Minute)
	testing.expect(t, _bridge_write("capped", grant_source({"act:sessions=1"}, "1h", soon, false)))
	testing.expect(t, _bridge_write("shorter", grant_source({"act:sessions=1"}, "5m", soon, false)))
	testing.expect(t, _bridge_write("private", grant_source({"act:sessions=1"}, "never", 0, true)))
	act1 := proto.Guest_Req{cls = .Act, session_id = 1}
	act2 := proto.Guest_Req{cls = .Act, session_id = 2}
	capped, _ := grant_load(_grant_test_path("capped"))
	if !testing.expect(t, capped.ok, capped.err) do return
	exp := capped.contract.act.rule.expiry
	testing.expect(t, !exp.local_only, "no local_only is forced")
	testing.expect(t, exp.duration > 9 * time.Minute && exp.duration <= 10 * time.Minute, "the absolute deadline caps a longer duration")
	testing.expect(t, proto.contract_allows(capped.contract, act1, .Remote), "a Remote may act on the granted session")
	testing.expect(t, !proto.contract_allows(capped.contract, act2, .Remote), "but not on another")
	shorter, _ := grant_load(_grant_test_path("shorter"))
	testing.expect_value(t, shorter.contract.act.rule.expiry.duration, 5 * time.Minute)
	local, _ := grant_load(_grant_test_path("private"))
	testing.expect(t, local.contract.act.rule.expiry.local_only, "a `never` grant stays local_only")
	testing.expect(t, !proto.contract_allows(local.contract, act1, .Remote), "and gives a Remote nothing")
	testing.expect(t, proto.contract_allows(local.contract, act1, .Local), "while a Local keeps it")
}
