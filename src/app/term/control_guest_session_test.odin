package term

// A-I2 for a remote guest: closing its group detaches the tab but never kills
// the session the core created for it.

import "core:strings"
import "core:testing"

import proto "../../features/session_proto"
import plat_ipc "../../../packages/ipc"
import sess_feat "../../features/session"

Guest_Session_Rel :: struct {
	killed: int,
	kept:   [dynamic]^sess_feat.Terminal_Session,
}

@(private = "file")
_guest_session_release :: proc(user: rawptr, sess: ^sess_feat.Terminal_Session, kill: bool) {
	rel := (^Guest_Session_Rel)(user)
	if kill {
		rel.killed += 1
	} else {
		append(&rel.kept, sess)
	}
}

@(test)
test_guest_group_close_keeps_session :: proc(t: ^testing.T) {
	s: Ctl_Socket
	if !ctl_socket_open(&s, t) do return
	defer ctl_socket_close(&s)
	app, at, ok := _ctl_test_app(t, &s)
	if !ok do return
	defer _ctl_test_app_close(app)
	_guest_client_ready(app)
	rel := Guest_Session_Rel{}
	defer {
		_guest_client_done(app)
		for sess in rel.kept do sess_feat.session_destroy(sess)
		delete(rel.kept)
	}
	app.mux.provider = {user = &rel, release = _guest_session_release}

	buf: [proto.CONTROL_MAX_REPLY]u8
	_guest_expect(t, app, at, "as=g group new", "ok\n", buf[:])
	tab := _guest_expect(t, app, at, "as=g tab new --group g --session 7", "ok\n", buf[:])
	tab_id := _guest_reply_id(t, tab)
	testing.expect(t, tab_id > 0, "guest tab was created")
	_guest_expect(t, app, at, "as=g group close g", "ok\n", buf[:])

	testing.expect_value(t, rel.killed, 0)
	testing.expect_value(t, len(rel.kept), 1)
	testing.expect(t, len(app.tabs_mgr.entries) == 0, "the group's tab is gone")
	testing.expect(t, control_guest_group(app, "g") == nil, "the guest group is gone")
	reply, err := run_client(app, at, "as=g group ls --json", buf[:])
	testing.expect_value(t, err.kind, plat_ipc.Error_Kind.None)
	testing.expect(t, strings.has_suffix(strings.trim_space(reply), "[]"), reply)
}
