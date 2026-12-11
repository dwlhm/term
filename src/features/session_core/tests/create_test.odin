package feature_session_core_tests

// CREATE without caps (`term session new`) makes a session for someone else
// to attach: it answers the id on no channel and the program runs on.

import "core:testing"
import "core:time"
import proto "../../../../packages/session_wire"
import rt "../../session_runtime"
import api "../../session_api"
import ipc "../../../../packages/ipc"

@(test)
test_create_without_caps_only_creates :: proc(t: ^testing.T) {
	tiers := tiers_start()
	c: ipc.Client
	if !testing.expect(t, rt.session_open(&c, .Cli, false).kind == .None, "cli connected") {
		_ = tiers_stop(tiers)
		return
	}
	spec: proto.Spawn_Msg
	argv := [?]string{"/bin/sh", "-c", "echo CREATED_ONLY; /bin/sleep 100"}
	for a, i in argv do spec.argv[i] = a
	spec.argc, spec.cols, spec.rows = len(argv), 80, 24
	id, err := api.api_new(&c, &spec)
	testing.expectf(t, err.kind == .None && id != 0, "created session %d (%v)", id, err)
	ipc.client_close(&c) // nothing was attached: the session stays
	testing.expect(t, _shows(id, "CREATED_ONLY"), "the program runs with nobody attached")
	testing.expect(t, cli_kill(id), "killed")
	testing.expect(t, tiers_stop(tiers), "tiers end")
}

@(test)
test_create_rejects_live_duplicate_name :: proc(t: ^testing.T) {
	tiers := tiers_start()
	c: ipc.Client
	if !testing.expect(t, rt.session_open(&c, .Cli, false).kind == .None, "cli connected") {
		_ = tiers_stop(tiers)
		return
	}
	spec: proto.Spawn_Msg
	argv := [?]string{"/bin/cat"}
	for a, i in argv do spec.argv[i] = a
	spec.argc, spec.cols, spec.rows, spec.name = len(argv), 80, 24, "inbox"
	first, err := api.api_new(&c, &spec)
	if !testing.expectf(t, err.kind == .None && first != 0, "first session %d (%v)", first, err) {
		ipc.client_close(&c)
		_ = tiers_stop(tiers)
		return
	}

	_, dup := api.api_new(&c, &spec)
	if !testing.expect(t, dup.kind == .Failed, "duplicate name fails") {
		_ = cli_kill(first)
		ipc.client_close(&c)
		_ = tiers_stop(tiers)
		return
	}
	testing.expectf(t, proto.Fail_Code(dup.code) == .Name_Taken, "code 10, got %d", dup.code)
	testing.expect_value(t, dup.reason, "session named inbox already exists (id 1)")

	spec.name = ""
	second, err2 := api.api_new(&c, &spec)
	if testing.expectf(t, err2.kind == .None && second != 0, "empty names may repeat (%v)", err2) {
		_ = cli_kill(second)
	}
	testing.expect(t, cli_kill(first), "killed first")
	ipc.client_close(&c)
	testing.expect(t, tiers_stop(tiers), "tiers end")
}

@(private = "file")
_shows :: proc(id: u32, text: string) -> bool {
	for _ in 0 ..< 100 {
		if contains(cli_screen(id), text) do return true
		time.sleep(20 * time.Millisecond)
	}
	return false
}
