package ipc_contract

// P50: client_release hands the socket over between frames, past HELLO: the
// new owner speaks the protocol on it as the client did; notices already
// read are dropped; a started request keeps it from being released.

import "core:sys/posix"
import "core:testing"
import "core:time"
import ipc "../"
import codec "../codec"

// _echo_and_tell answers PING, then sends a notice the client never takes.
@(private = "file")
_echo_and_tell :: proc(o: ^Owner, ev: ipc.Server_Event) {
	req, ok := ev.(ipc.Request)
	if !ok || req.kind != TEST_PING do return
	v: u32
	if !ipc.request_decode(&req, &v, dec_u32) do return
	reply_u32(&o.srv, req, v)
	b := u32le_bytes(v)
	ipc.notify(&o.srv, req.peer, TEST_CHANGED, b[:])
}

@(test)
test_P50_a_released_client_is_spoken_on_by_its_new_owner :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 20 * time.Second)
	dir := test_dir()
	defer test_dir_remove(dir)
	o := Owner{handle = _echo_and_tell}
	if !owner_open(t, &o, {dir, "s"}) do return
	defer owner_close(&o)
	c: ipc.Client
	if !open_client(t, &c, {dir, "s"}) do return
	if !ping(t, &c, 7) do return
	tk, serr := ipc.client_start(&c, TEST_PING, []u8{8, 0, 0, 0})
	if !expect_ok(t, serr, "client_start") do return
	_, busy := ipc.client_release(&c)
	testing.expectf(t, busy.kind == .Busy, "a started request keeps the client: %v", busy)
	got := false
	for !got {
		ev, perr := ipc.client_poll(&c, 2 * time.Second)
		if !expect_ok(t, perr, "the started request is answered") do break
		if a, is := ev.(ipc.Late_Answer); is && a.ticket == tk do got = true
	}
	time.sleep(50 * time.Millisecond) // the notice after the answer is read with it or soon after
	fd, rerr := ipc.client_release(&c)
	if !expect_ok(t, rerr, "client_release") do return
	defer posix.close(fd)
	_, closed := ipc.client_release(&c)
	testing.expect(t, closed.kind == .Closed, "a released client is closed")
	// the new owner: plain frames on the socket, no HELLO
	if !testing.expect(t, raw_request(fd, 100, TEST_PING, []u8{42, 0, 0, 0}), "PING written") do return
	buf: [64]u8
	for {
		f, ok := raw_frame(fd, buf[:], 2000)
		if !testing.expect(t, ok, "a frame came") do return
		if f.kind == TEST_CHANGED do continue // a notice that came after the release
		r := codec.wire_reader(f.body)
		req, v := codec.wr_u32(&r), codec.wr_u32(&r)
		testing.expectf(t, f.kind == TEST_PONG && req == 100 && v == 42, "PONG to the new owner: kind %d req %d v %d", f.kind, req, v)
		break
	}
}
