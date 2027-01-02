package ipc_contract

// P9 (FAIL codes the package shares or keeps), P16–P18: the Server's side of a request. Raw peers
// send exactly the frames under test; the server runs on the test thread.

import "core:sys/posix"
import "core:testing"
import "core:time"
import ipc "../"
import codec "../codec"
import wait "../../wait"

// _one_request: an inline server with one raw peer that sent PING(req).
@(private = "file")
_one_request :: proc(t: ^testing.T, in_: ^Inline, dir: string, req: u32, opts := ipc.Server_Opts{}) -> (r: ipc.Request, fd: posix.FD, ok: bool) {
	at := ipc.Endpoint{dir, "s"}
	if !inline_open(t, in_, at, opts) do return
	fd = inline_dial(at)
	body := u32le_bytes(5)
	raw_request(fd, req, TEST_PING, body[:])
	r, ok = inline_request(in_)
	testing.expect(t, ok, "the PING never reached the server")
	return
}

@(private = "file")
_assert_dir: [256]u8

// remove_after_assert removes dir even when the test ends in its expected
// assert: the runner still runs cleanups then, but the test's own memory and
// defers are gone, so the path is kept in a fixed buffer.
remove_after_assert :: proc(t: ^testing.T, dir: string) {
	n := copy(_assert_dir[:len(_assert_dir) - 1], dir)
	_assert_dir[n] = 0
	testing.cleanup(t, proc(_: rawptr) { test_dir_remove(string(cstring(&_assert_dir[0]))) }, nil)
}

@(private = "file")
_reserved_code_asserts :: proc(t: ^testing.T, code: u8) {
	testing.set_fail_timeout(t, 10 * time.Second)
	dir := test_dir()
	remove_after_assert(t, dir)
	in_: Inline
	req, fd, ok := _one_request(t, &in_, dir, 1)
	if !ok do return
	defer { posix.close(fd); inline_close(&in_) }
	testing.expect_assert_message(t, ASSERT_RESERVED_FAIL)
	ipc.fail(&in_.srv, req, code, "reserved")
}

// FAIL_VERSION belongs to the handshake: an application never sends it.
@(test) test_P9_fail_with_version_code_asserts :: proc(t: ^testing.T) { _reserved_code_asserts(t, ipc.FAIL_VERSION) }

// FAIL_BAD_REQUEST, FAIL_BUSY and FAIL_TIMEOUT keep their meaning when the
// application sends them (a body it cannot use, a limit it hit, a wait that
// ran out): they reach the client as Error{.Failed, code} (spec v23 K10).
@(private = "file")
_Coded :: struct {
	code: u8,
}

@(private = "file")
_shared_code_reaches_the_client :: proc(t: ^testing.T, code: u8) {
	testing.set_fail_timeout(t, 10 * time.Second)
	dir := test_dir()
	defer test_dir_remove(dir)
	coded := _Coded{code}
	o := Owner{data = &coded, handle = proc(o: ^Owner, ev: ipc.Server_Event) {
		if req, ok := ev.(ipc.Request); ok do ipc.fail(&o.srv, req, (^_Coded)(o.data).code, "shared")
	}}
	if !owner_open(t, &o, {dir, "s"}) do return
	defer owner_close(&o)
	c: ipc.Client
	if !open_client(t, &c, {dir, "s"}) do return
	defer ipc.client_close(&c)
	b := u32le_bytes(1)
	_, err := ipc.client_call(&c, TEST_PING, b[:])
	expect_kind(t, err, .Failed, "PING")
	testing.expect_value(t, err.code, code)
	testing.expect_value(t, err.reason, "shared")
}

@(test) test_P9_application_sends_bad_request :: proc(t: ^testing.T) { _shared_code_reaches_the_client(t, ipc.FAIL_BAD_REQUEST) }
@(test) test_P9_application_sends_busy :: proc(t: ^testing.T) { _shared_code_reaches_the_client(t, ipc.FAIL_BUSY) }
@(test) test_P9_application_sends_timeout :: proc(t: ^testing.T) { _shared_code_reaches_the_client(t, ipc.FAIL_TIMEOUT) }

@(test)
test_P16_second_reply_asserts :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	dir := test_dir()
	remove_after_assert(t, dir)
	in_: Inline
	req, fd, ok := _one_request(t, &in_, dir, 1)
	if !ok do return
	defer { posix.close(fd); inline_close(&in_) }
	reply_u32(&in_.srv, req, 1)
	testing.expect_assert_message(t, ASSERT_SECOND_REPLY)
	reply_u32(&in_.srv, req, 2)
}

// A peer that sends far more than the server reads at once and closes at
// once: every request still arrives with a body that stays as sent until the
// next poll_set_wait, then Peer_Left, and the slot is free.
@(test)
test_P16_requests_of_a_peer_that_left_all_arrive :: proc(t: ^testing.T) {
	REQUESTS :: 200
	testing.set_fail_timeout(t, 10 * time.Second)
	dir := test_dir()
	defer test_dir_remove(dir)
	in_: Inline
	if !inline_open(t, &in_, {dir, "s"}, {max_peers = 1, max_open = 2 * REQUESTS, max_payload = 256}) do return
	defer inline_close(&in_)
	fd := inline_dial({dir, "s"})
	_, ok := inline_next(&in_, 1000, ipc.Peer_Joined)
	if !testing.expect(t, ok && inline_take_hello(fd), "the peer did not join") do return
	// One write: nobody reads yet, and Linux counts every small one against
	// the send buffer with its overhead.
	wire: [REQUESTS * (FRAME_HEAD + 8)]u8
	size := 0
	for i in 1 ..= REQUESTS {
		number := u32le_bytes(u32(i))
		payload: [8]u8 // the request number, then the same as its body
		copy(payload[:4], number[:])
		copy(payload[4:], number[:])
		size += len(frame_bytes(wire[size:], TEST_PING, 0, payload[:]))
	}
	testing.expect(t, raw_write(fd, wire[:size]), "the peer could not send")
	posix.close(fd)
	got, left := 0, false
	due := now_ns() + 2_000_000_000
	for !left && now_ns() < due {
		held: [REQUESTS]ipc.Request
		n := 0
		for ev in ipc.server_next(&in_.srv) {
			#partial switch e in ev {
			case ipc.Request:
				if n < REQUESTS do held[n] = e
				n += 1
			case ipc.Peer_Left: left = true
			}
		}
		for &req, i in held[:min(n, REQUESTS)] {
			r := ipc.request_peek(&req)
			if !testing.expect_value(t, codec.wr_u32(&r), u32(got + i + 1)) do return
		}
		got += n
		if !left do wait.wait(&in_.set, due)
	}
	testing.expect_value(t, got, REQUESTS)
	testing.expect(t, left, "no Peer_Left for the peer that closed")
	b := inline_dial({dir, "s"})
	defer posix.close(b)
	_, joined := inline_next(&in_, 1000, ipc.Peer_Joined)
	testing.expect(t, joined, "the slot of the peer that left is still taken")
}

@(test)
test_P16_reply_to_a_peer_that_left_reaches_nobody :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	dir := test_dir()
	defer test_dir_remove(dir)
	in_: Inline
	stale, a, ok := _one_request(t, &in_, dir, 1, {max_peers = 1})
	if !ok do return
	defer inline_close(&in_)
	posix.close(a)
	_, ok = inline_next(&in_, 2000, ipc.Peer_Left)
	testing.expect(t, ok, "no Peer_Left for the peer that closed")
	b := inline_dial({dir, "s"}) // takes the one slot the old peer had
	defer posix.close(b)
	inline_pump(&in_, 100)
	if !testing.expect(t, inline_take_hello(b), "the new peer got no HELLO") do return
	reply_u32(&in_.srv, stale, 1)
	inline_pump(&in_, 300)
	testing.expect(t, raw_silent(b, 0), "the new peer received the old peer's answer")
	body := u32le_bytes(5)
	raw_request(b, 1, TEST_PING, body[:]) // same req number, its own request
	fresh, got := inline_request(&in_)
	if !testing.expect(t, got, "the new peer's PING never arrived") do return
	testing.expect(t, fresh.peer != stale.peer, "a new peer in the same slot has the same Peer")
	reply_u32(&in_.srv, fresh, 6)
	inline_pump(&in_, 100)
	buf: [64]u8
	f, read := raw_frame(b, buf[:], 1000)
	testing.expect(t, read && f.kind == TEST_PONG && raw_req(f) == 1, "the new peer did not get its own answer")
	testing.expect(t, raw_silent(b, 100), "the new peer got more than one answer")
}

// expect_fail reads the next frame from fd and checks it is FAIL(req, code).
expect_fail :: proc(t: ^testing.T, fd: posix.FD, req: u32, code: u8, loc := #caller_location) -> bool {
	buf: [512]u8
	f, ok := raw_frame(fd, buf[:], 1000)
	m, is_fail := raw_fail(f)
	good := ok && is_fail && m.req == req && m.code == code
	testing.expectf(t, good, "want FAIL req %d code %d, got kind %d %v", req, code, f.kind, m, loc = loc)
	return good
}

@(test)
test_P17_bad_req_numbers_and_too_many_open :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	dir := test_dir()
	defer test_dir_remove(dir)
	in_: Inline
	if !inline_open(t, &in_, {dir, "s"}, {max_open = 2}) do return
	defer inline_close(&in_)
	fd := inline_dial({dir, "s"})
	defer posix.close(fd)
	body := u32le_bytes(5)
	for req in ([]u32{0, 5, 5, 6, 7}) do raw_request(fd, req, TEST_PING, body[:]) // 5 twice; 7 is the third open
	seen := inline_pump(&in_, 300)
	testing.expect_value(t, seen, 2) // req 5 and 6 only
	if !testing.expect(t, inline_take_hello(fd), "no HELLO") do return
	expect_fail(t, fd, 0, ipc.FAIL_BAD_REQUEST)
	expect_fail(t, fd, 5, ipc.FAIL_BAD_REQUEST)
	expect_fail(t, fd, 7, ipc.FAIL_BUSY)
}

// Every request row of the test catalog takes one u32; each gets a body cut
// short and one with a byte to spare.
@(private = "file")
_bad_bodies := [?][]u8{{1, 2}, {1, 2, 3, 4, 5}}

@(test)
test_P18_bodies_that_do_not_decode :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	dir := test_dir()
	defer test_dir_remove(dir)
	in_: Inline
	if !inline_open(t, &in_, {dir, "s"}) do return
	defer inline_close(&in_)
	fd := inline_dial({dir, "s"})
	defer posix.close(fd)
	inline_pump(&in_, 50)
	if !testing.expect(t, inline_take_hello(fd), "no HELLO") do return
	req := u32(1)
	for row in test_catalog do if !row.notice {
		for body in _bad_bodies {
			raw_request(fd, req, row.request, body)
			r, ok := inline_request(&in_)
			if !testing.expectf(t, ok, "kind %d body %v never arrived", row.request, body) do return
			v: u32
			testing.expectf(t, !ipc.request_decode(&r, &v, dec_u32), "kind %d body %v decoded", row.request, body)
			inline_pump(&in_, 50)
			expect_fail(t, fd, req, ipc.FAIL_BAD_REQUEST)
			req += 1
		}
	}
}
