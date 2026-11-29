package term

// W4-4a: G-L7 links owner sessions through the grant file. Config dirs, OS
// auth and the core MSG_LIST answer are all injected; the bridge is real.

import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import proto "../../features/session_proto"
import auth "../../platform/osauth"

Session_List_Cap :: struct {
	ids:   []u32,
	code:  int,
	calls: int,
}

Session_Cmd :: struct {
	args: []string,
	ask:  ^Grant_Test_Auth,
	list: ^Session_List_Cap,
}

Session_Bridge_Cap :: struct {
	calls: int,
	m:     proto.Narrow_Request,
}

@(private = "file")
_session_list :: proc(data: rawptr) -> (ids: []u32, code: int) {
	cap := cast(^Session_List_Cap)data
	cap.calls += 1
	return cap.ids, cap.code
}

@(private = "file")
_session_run :: proc(args: []string, ask: ^Grant_Test_Auth, list: ^Session_List_Cap) -> int {
	return app_cli_grant_allow_with_io(args, _grant_fake_auth, ask, _session_list, list)
}

@(private = "file")
_session_create :: proc(ask: ^Grant_Test_Auth, list: ^Session_List_Cap) -> bool {
	args := []string{"g", "--class", "observe:sessions=own", "--class", "act:sessions=own"}
	return _session_run(args, ask, list) == 0
}

@(private = "file")
_session_cmd_capture :: proc(data: rawptr) -> int {
	ctx := cast(^Session_Cmd)data
	return _session_run(ctx.args, ctx.ask, ctx.list)
}

@(private = "file")
_session_bridge_connect :: proc(name: string, m: proto.Narrow_Request, data: rawptr) -> (posix.FD, int) {
	cap := cast(^Session_Bridge_Cap)data
	cap.calls += 1
	cap.m = m
	p: [2]posix.FD
	if posix.pipe(&p) != .OK do return -1, 1
	posix.close(p[1])
	return p[0], 0
}

@(private = "file")
_session_bridge_run :: proc(args: []string, cap: ^Session_Bridge_Cap) -> int {
	p: [2]posix.FD
	if posix.pipe(&p) != .OK do return -1
	posix.close(p[1])
	saved := posix.dup(0)
	defer posix.close(saved)
	posix.dup2(p[0], 0)
	code := app_cli_guest_bridge_with(args, _session_bridge_connect, cap)
	posix.dup2(saved, 0)
	posix.close(p[0])
	return code
}

@(private = "file")
_session_read :: proc(name: string) -> string {
	data, err := os.read_entire_file(_grant_test_path(name), context.temp_allocator)
	if err != nil do return ""
	return string(data)
}

@(test)
test_g_l7_linked_session_is_own_union_list :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	asked := Grant_Test_Auth{}
	list := Session_List_Cap{ids = []u32{3, 4}}
	if !testing.expect(t, _session_create(&asked, &list), "create grant") do return
	testing.expect_value(t, _session_run({"g", "--session", "3"}, &asked, &list), 0)
	testing.expect_value(t, asked.calls, 2)
	res, _ := grant_load(_grant_test_path("g"))
	if !testing.expect(t, res.ok, res.err) do return
	c := res.contract
	own := proto.Guest_Req{cls = .Observe, target_own = true, session_id = 99}
	three := proto.Guest_Req{cls = .Observe, target_other = true, session_id = 3}
	four := proto.Guest_Req{cls = .Observe, target_other = true, session_id = 4}
	act := proto.Guest_Req{cls = .Act, target_other = true, session_id = 3}
	testing.expect(t, strings.contains(_session_read("g"), "own = true, 3"), "Lua keeps own and the linked id")
	testing.expect(t, proto.contract_allows(c, own), "own stays allowed")
	testing.expect(t, proto.contract_allows(c, three), "linked session is allowed")
	testing.expect(t, !proto.contract_allows(c, four), "another session stays denied")
	testing.expect(t, proto.contract_allows(c, act), "act class also received the id")
}

@(test)
test_link_requires_an_existing_grant_and_session :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	asked := Grant_Test_Auth{}
	list := Session_List_Cap{ids = []u32{3}}
	missing := Session_Cmd{{"absent", "--session", "3"}, &asked, &list}
	_, err := _grant_capture(posix.FD(2), _session_cmd_capture, &missing)
	testing.expect(t, strings.contains(err, "create it first with --class"), err)
	if !testing.expect(t, _session_create(&asked, &list), "create grant") do return
	unknown := Session_Cmd{{"g", "--session", "9"}, &asked, &list}
	testing.expect_value(t, _session_cmd_capture(&unknown), 1)
	list.code = 1
	testing.expect_value(t, _session_cmd_capture(&unknown), 1)
	testing.expect_value(t, list.calls, 2)
}

@(test)
test_link_auth_failure_keeps_the_grant_byte_for_byte :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	asked := Grant_Test_Auth{}
	list := Session_List_Cap{ids = []u32{3}}
	if !testing.expect(t, _session_create(&asked, &list), "create grant") do return
	before := _session_read("g")
	asked.problem = .Failed
	testing.expect_value(t, _session_run({"g", "--session", "3"}, &asked, &list), 5)
	testing.expect_value(t, asked.calls, 2)
	testing.expect(t, strings.contains(asked.reason, "--session"), asked.reason)
	testing.expect_value(t, _session_read("g"), before)
}

@(test)
test_unlink_session_narrows_without_auth :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	asked := Grant_Test_Auth{}
	list := Session_List_Cap{ids = []u32{3, 5}}
	if !testing.expect(t, _session_create(&asked, &list), "create grant") do return
	testing.expect_value(t, _session_run({"g", "--session", "3", "--session", "5"}, &asked, &list), 0)
	calls := asked.calls
	testing.expect_value(t, _session_run({"g", "--unlink-session", "3"}, &asked, &list), 0)
	testing.expect_value(t, asked.calls, calls)
	res, _ := grant_load(_grant_test_path("g"))
	if !testing.expect(t, res.ok, res.err) do return
	three := proto.Guest_Req{cls = .Observe, target_other = true, session_id = 3}
	five := proto.Guest_Req{cls = .Act, target_other = true, session_id = 5}
	own := proto.Guest_Req{cls = .Observe, target_own = true, session_id = 99}
	testing.expect(t, !proto.contract_allows(res.contract, three), "unlinked id is denied")
	testing.expect(t, proto.contract_allows(res.contract, five), "other linked id stays")
	testing.expect(t, proto.contract_allows(res.contract, own), "own stays")
}

@(test)
test_grant_ls_shows_linked_sessions :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	asked := Grant_Test_Auth{}
	list := Session_List_Cap{ids = []u32{3, 5}}
	if !testing.expect(t, _session_create(&asked, &list), "create grant") do return
	testing.expect_value(t, _session_run({"g", "--session", "3", "--session", "5"}, &asked, &list), 0)
	code, out := _grant_capture(posix.FD(1), _grant_ls_capture, nil)
	testing.expect_value(t, code, 2)
	testing.expect(t, strings.contains(out, `"linked"`), out)
	testing.expect(t, strings.contains(out, `"3"`), out)
	testing.expect(t, strings.contains(out, `"5"`), out)
}

@(test)
test_guest_bridge_reads_a_linked_session :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	asked := Grant_Test_Auth{}
	list := Session_List_Cap{ids = []u32{3}}
	if !testing.expect(t, _session_create(&asked, &list), "create grant") do return
	before := Session_Bridge_Cap{}
	testing.expect_value(t, _session_bridge_run({"g"}, &before), 0)
	three := proto.Guest_Req{cls = .Observe, target_other = true, session_id = 3}
	testing.expect(t, !proto.contract_allows(before.m.contract, three), "read refused before link")
	testing.expect_value(t, _session_run({"g", "--session", "3"}, &asked, &list), 0)
	after := Session_Bridge_Cap{}
	testing.expect_value(t, _session_bridge_run({"g"}, &after), 0)
	testing.expect_value(t, after.calls, 1)
	testing.expect(t, proto.contract_allows(after.m.contract, three), "read allowed after link")
	four := proto.Guest_Req{cls = .Observe, target_other = true, session_id = 4}
	testing.expect(t, !proto.contract_allows(after.m.contract, four), "other session still refused")
	own := proto.Guest_Req{cls = .Observe, target_own = true, session_id = 99}
	testing.expect(t, proto.contract_allows(after.m.contract, own), "guest keeps its own sessions")
}
