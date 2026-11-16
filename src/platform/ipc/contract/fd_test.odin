package platform_ipc_contract

// P42–P45: file descriptors over a stream channel (SCM_RIGHTS). An fd reaches
// only a client that opted in, in order among the fds (not with DATA: fd
// messages travel with control frames, ahead of DATA); nobody else can make a
// process hold an fd; no path leaks one.

import "core:c"
import "core:fmt"
import "core:sys/posix"
import "core:testing"
import "core:time"
import ipc "../"

@(private = "file")
_FD_KIND :: u8(42)

// _send_fds: JOB(n) opens a stream and sends n DATA "d<i>" each followed by
// an fd (a pipe holding "fd<i>") with body "b<i>"; the owner closes its fds.
@(private = "file")
_send_fds :: proc(o: ^Owner, ev: ipc.Server_Event) {
	e, is_req := ev.(ipc.Request)
	if !is_req || e.kind != TEST_JOB {
		echo(o, ev)
		return
	}
	req := e
	count: u32
	if !ipc.request_decode(&req, &count, dec_u32) do return
	n := int(count)
	ch, ok := ipc.server_stream_open(&o.srv, e.peer, false)
	if !ok {
		ipc.fail(&o.srv, e, 21, "no stream")
		return
	}
	reply_u32(&o.srv, e, ch)
	for i in 0 ..< n {
		ipc.server_stream_data(&o.srv, e.peer, ch, transmute([]u8)fmt.tprintf("d%d", i))
		fds: [2]posix.FD
		if posix.pipe(&fds) != .OK do return
		msg := fmt.tprintf("fd%d", i)
		posix.write(fds[1], raw_data(msg), c.size_t(len(msg)))
		posix.close(fds[1])
		_ = ipc.server_stream_fd(&o.srv, e.peer, ch, _FD_KIND, fds[0], transmute([]u8)fmt.tprintf("b%d", i))
		posix.close(fds[0])
	}
}

@(private = "file")
_open_fds :: proc() -> (n: int) {
	for fd in 0 ..< 1024 do if is_open(posix.FD(fd)) do n += 1
	return
}

@(private = "file")
_job :: proc(t: ^testing.T, c: ^ipc.Client, n: u32) -> (channel: u32, ok: bool) {
	body := u32le_bytes(n)
	a, err := ipc.client_call(c, TEST_JOB, body[:])
	if !expect_ok(t, err, "JOB") do return
	return answer_u32(a)
}

@(test)
test_P42_fds_arrive_in_order_and_readable :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 20 * time.Second)
	dir := test_dir()
	defer test_dir_remove(dir)
	o := Owner{handle = _send_fds}
	if !owner_open(t, &o, {dir, "s"}) do return
	defer owner_close(&o)
	c: ipc.Client
	if !expect_ok(t, ipc.client_open(&c, {dir, "s"}, test_protocol(), {role = TEST_ROLE_CLIENT, accept_fds = true}), "client_open") do return
	defer ipc.client_close(&c)
	channel, ok := _job(t, &c, 3)
	if !ok do return
	// fds keep their order among themselves; DATA is a byte stream of its own
	// (control frames, fds included, go ahead of it), so it is checked whole.
	data := make([dynamic]u8, context.temp_allocator)
	fds := 0
	deadline := time.tick_add(time.tick_now(), 3 * time.Second)
	for (fds < 3 || len(data) < 6) && time.tick_diff(time.tick_now(), deadline) > 0 {
		ev, err := ipc.client_poll(&c, 200 * time.Millisecond)
		if err.kind == .Timeout do continue
		if !expect_ok(t, err, "poll") do return
		#partial switch e in ev {
		case ipc.Stream_Data:
			if e.channel == channel do append(&data, ..e.bytes)
		case ipc.Stream_Fd:
			want := fmt.tprintf("fd%d", fds)
			testing.expectf(t, e.kind == _FD_KIND && string(e.body) == fmt.tprintf("b%d", fds), "fd %d came with body %q", fds, string(e.body))
			buf: [16]u8
			n := posix.read(e.fd, raw_data(buf[:]), len(buf))
			posix.close(e.fd)
			testing.expectf(t, n > 0 && string(buf[:n]) == want, "fd %d reads %q, want %q", fds, string(buf[:max(n, 0)]), want)
			fds += 1
		}
	}
	testing.expect_value(t, fds, 3)
	testing.expect_value(t, string(data[:]), "d0d1d2")
}

@(test)
test_P43_a_client_that_did_not_opt_in_drops_the_link_and_keeps_no_fd :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 20 * time.Second)
	dir := test_dir()
	defer test_dir_remove(dir)
	o := Owner{handle = _send_fds}
	if !owner_open(t, &o, {dir, "s"}) do return
	defer owner_close(&o)
	before := _open_fds()
	c: ipc.Client
	if !open_client(t, &c, {dir, "s"}) do return
	if _, ok := _job(t, &c, 2); !ok do return
	deadline := time.tick_add(time.tick_now(), 3 * time.Second)
	for time.tick_diff(time.tick_now(), deadline) > 0 {
		_, err := ipc.client_poll(&c, 100 * time.Millisecond)
		if err.kind != .None && err.kind != .Timeout do break
	}
	ipc.client_close(&c)
	time.sleep(200 * time.Millisecond) // the owner drops the peer
	testing.expectf(t, _open_fds() <= before, "open fds %d after, %d before", _open_fds(), before)
}

// A client cannot make the server hold an fd: one sent to it is closed and
// the peer dropped.
@(test)
test_P44_the_server_refuses_fds :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 20 * time.Second)
	dir := test_dir()
	defer test_dir_remove(dir)
	o := Owner{handle = echo}
	if !owner_open(t, &o, {dir, "s"}) do return
	defer owner_close(&o)
	fd := raw_dial({dir, "s"})
	if !testing.expect(t, fd >= 0 && raw_hello(fd), "raw client joined") do return
	before := _open_fds()
	pipe: [2]posix.FD
	if !testing.expect(t, posix.pipe(&pipe) == .OK, "pipe") do return
	buf: [64]u8
	frame := frame_bytes(buf[:], TEST_PING, 0, {0, 0, 0, 0})
	testing.expect(t, _send_with_fd(fd, frame, pipe[0]), "sent a frame with an fd")
	posix.close(pipe[0])
	posix.close(pipe[1])
	testing.expect(t, raw_closed(fd, 2000), "the server dropped the peer")
	posix.close(fd)
	time.sleep(100 * time.Millisecond)
	testing.expectf(t, _open_fds() <= before - 1, "the server kept an fd: %d open, %d before", _open_fds(), before)
}

@(test)
test_P45_fds_queued_for_a_peer_that_left_are_closed :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 20 * time.Second)
	dir := test_dir()
	defer test_dir_remove(dir)
	o := Owner{handle = _send_fds}
	if !owner_open(t, &o, {dir, "s"}) do return
	defer owner_close(&o)
	before := _open_fds()
	c: ipc.Client
	if !expect_ok(t, ipc.client_open(&c, {dir, "s"}, test_protocol(), {role = TEST_ROLE_CLIENT, accept_fds = true}), "client_open") do return
	if _, ok := _job(t, &c, 6); !ok do return
	ipc.client_close(&c) // never reads the fds
	time.sleep(300 * time.Millisecond)
	testing.expectf(t, _open_fds() <= before, "open fds %d after, %d before", _open_fds(), before)
}

@(private = "file")
_send_with_fd :: proc(sock: posix.FD, data: []u8, fd: posix.FD) -> bool {
	control: [64]u64
	iov := posix.iovec{iov_base = raw_data(data), iov_len = c.size_t(len(data))}
	msg := posix.msghdr{msg_iov = &iov, msg_iovlen = 1, msg_control = &control, msg_controllen = size_of(control)}
	cm := posix.CMSG_FIRSTHDR(&msg)
	hdr_size := uintptr(posix.CMSG_DATA(cm)) - uintptr(cm)
	cm.cmsg_level, cm.cmsg_type = posix.SOL_SOCKET, posix.SCM_RIGHTS
	cm.cmsg_len = type_of(cm.cmsg_len)(hdr_size + size_of(posix.FD))
	(^posix.FD)(posix.CMSG_DATA(cm))^ = fd
	msg.msg_controllen = type_of(msg.msg_controllen)(cm.cmsg_len)
	return posix.sendmsg(sock, &msg, {}) == c.ssize_t(len(data))
}
