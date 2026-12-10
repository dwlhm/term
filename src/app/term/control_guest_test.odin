package term

// G-L5 over the real ctl.sock: a remote principal gets one group, and every
// group/tab verb stays inside it. Owner requests (no as= prefix) keep working.

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:testing"

import ctrl_feat "../../features/control"
import client_feat "../../features/session_client"
import proto "../../features/session_proto"
import plat_ipc "../../../packages/ipc"
import sess_feat "../../features/session"

_guest_client_ready :: proc(app: ^Term_App) {
	app.client.ops.buf = make([]u8, client_feat.CLIENT_OPS)
	app.client.events.buf = make([]u8, client_feat.CLIENT_EVENTS)
}

_guest_client_done :: proc(app: ^Term_App) {
	for p in app.mux.panes do if p.session != nil do sess_feat.session_destroy(p.session)
	delete(app.mux.panes)
	if len(app.client.ops.buf) > 0 do free(raw_data(app.client.ops.buf))
	if len(app.client.events.buf) > 0 do free(raw_data(app.client.events.buf))
	app.client.ops.buf, app.client.events.buf = nil, nil
}

_guest_expect :: proc(t: ^testing.T, app: ^Term_App, at: plat_ipc.Endpoint, line, want: string, buf: []u8) -> string {
	reply, err := run_client(app, at, line, buf)
	testing.expectf(t, err.kind == plat_ipc.Error_Kind.None, "%q: %s", line, plat_ipc.error_message(err))
	testing.expectf(t, strings.has_prefix(reply, want), "%q: got %q, want %q", line, reply, want)
	return reply
}

_guest_reply_id :: proc(t: ^testing.T, reply: string) -> u32 {
	_, _, _, body, _ := ctrl_feat.control_split_reply(reply)
	id, ok := strconv.parse_uint(strings.trim_space(body), 10)
	if !testing.expect(t, ok && id > 0 && id <= 0xFFFF_FFFF, "tab id in %q", reply) do return 0
	return u32(id)
}

@(test)
test_guest_layout_stays_inside_its_group :: proc(t: ^testing.T) {
	s: Ctl_Socket
	if !ctl_socket_open(&s, t) do return
	defer ctl_socket_close(&s)
	app, at, ok := _ctl_test_app(t, &s)
	if !ok do return
	defer _ctl_test_app_close(app)
	_guest_client_ready(app)
	defer _guest_client_done(app)
	buf: [proto.CONTROL_MAX_REPLY]u8

	owner := _guest_expect(t, app, at, "group new --name owner", "ok\n", buf[:])
	owner_id := _guest_reply_id(t, owner)
	_guest_expect(t, app, at, "as=g tab new --session 1", "err bad_request create a group first", buf[:])
	guest := _guest_expect(t, app, at, "as=g group new", "ok\n", buf[:])
	guest_id := _guest_reply_id(t, guest)
	testing.expect(t, guest_id != owner_id, "the guest gets its own group")
	_guest_expect(t, app, at, "as=g group new", "err busy", buf[:])
	_guest_expect(t, app, at, "as=g group rename 1 hijack", "err forbidden", buf[:])

	tab := _guest_expect(t, app, at, "as=g tab new --group g --session 1", "ok\n", buf[:])
	tab_id := _guest_reply_id(t, tab)
	_guest_expect(t, app, at, fmt.tprintf("as=g tab move %d --group owner", tab_id), "err forbidden", buf[:])
	_guest_expect(t, app, at, "as=g view ls", "err forbidden", buf[:])
	_guest_expect(t, app, at, "as=g pane close 1", "err forbidden", buf[:])

	ls := _guest_expect(t, app, at, "as=g group ls --json", "ok\n", buf[:])
	testing.expect(t, strings.contains(ls, fmt.tprintf(`"id":%d`, guest_id)), ls)
	testing.expect(t, strings.contains(ls, `"origin":"guest"`), ls)
	testing.expect(t, !strings.contains(ls, fmt.tprintf(`"id":%d`, owner_id)), ls)

	_guest_expect(t, app, at, "group rename 1 renamed", "ok\n", buf[:])
	_guest_expect(t, app, at, "view ls", "ok\n", buf[:])
	_guest_expect(t, app, at, "tab move 1 0", "ok\n", buf[:])
}
