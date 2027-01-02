package wait_tests

// Fake-driver contract tests for wait.Stream, wait.wait_one, and
// wait.last_os_error_text.

import "core:testing"
import wait ".."
import fake "../driver/fake"

@(test)
test_fake_stream_lifecycle_read_write_and_invalid :: proc(t: ^testing.T) {
	fake.register()
	fake.std_in = {read_data = transmute([]u8)string("hello"), is_tty = true}
	fake.std_out = {is_pipe = true}
	fake.std_err = {}
	fake.last_error_text = "broken pipe"

	// Invalid zero Stream is safe across all operations.
	z: wait.Stream
	testing.expect(t, !wait.stream_valid(z), "zero stream invalid")
	testing.expect(t, !wait.stream_is_tty(z) && !wait.stream_is_tty_or_pipe(z), "zero stream tty queries false")
	testing.expect(t, !wait.source_valid(wait.stream_wait_source(z)), "zero stream source invalid")
	_, dup_err := wait.stream_dup(z)
	testing.expect_value(t, dup_err, wait.Error.Closed)
	testing.expect_value(t, wait.stream_set_nonblocking(z, true), wait.Error.Closed)
	buf: [16]u8
	rn, reof, rwb, rerr := wait.stream_read(z, buf[:])
	testing.expect(t, rn == 0 && reof && !rwb && rerr == .None, "read on zero stream is EOF")
	wn, wwb, werr := wait.stream_write(z, buf[:1])
	testing.expect(t, wn == 0 && !wwb && werr == .Closed, "write on zero stream is Closed")
	testing.expect_value(t, wait.stream_write_all(z, buf[:1]), wait.Error.Closed)
	wait.stream_close(nil)
	wait.stream_close(&z)

	// Borrowed std_stream: stream_close clears without closing OS handle.
	in_s := wait.std_stream(.In)
	out_s := wait.std_stream(.Out)
	err_s := wait.std_stream(.Err)
	testing.expect(t, wait.stream_valid(in_s) && wait.stream_is_tty(in_s) && wait.stream_is_tty_or_pipe(in_s), "std_in tty")
	testing.expect(t, !wait.stream_is_tty(out_s) && wait.stream_is_tty_or_pipe(out_s), "std_out pipe")
	testing.expect(t, !wait.stream_is_tty(err_s) && !wait.stream_is_tty_or_pipe(err_s), "std_err regular")

	// Dup creates owned stream; closing it increments closes, closing borrowed does not.
	dup_s, derr := wait.stream_dup(in_s)
	testing.expect(t, derr == .None && wait.stream_valid(dup_s), "dup ok")
	wait.stream_close(&in_s)
	testing.expect(t, !wait.stream_valid(in_s) && fake.std_in.closes == 0, "borrowed close does not close OS handle")
	rn, reof, rwb, rerr = wait.stream_read(dup_s, buf[:])
	testing.expect(t, rn == 5 && !reof && !rwb && rerr == .None && string(buf[:rn]) == "hello", "read dup")
	fake.std_in.read_block = true
	rn, reof, rwb, rerr = wait.stream_read(dup_s, buf[:])
	testing.expect(t, rn == 0 && !reof && rwb && rerr == .None, "read would_block")
	fake.std_in.read_block = false
	fake.std_in.read_eof = true
	rn, reof, rwb, rerr = wait.stream_read(dup_s, buf[:])
	testing.expect(t, rn == 0 && reof && !rwb && rerr == .None, "read eof")
	wait.stream_close(&dup_s)
	wait.stream_close(&dup_s)
	testing.expect(t, !wait.stream_valid(dup_s) && fake.std_in.closes == 1, "owned close runs once")

	// stream_write_all & nonblocking error propagation.
	testing.expect_value(t, wait.stream_write_all(out_s, transmute([]u8)string("abc")), wait.Error.None)
	testing.expect_value(t, string(fake.std_out.write_buf[:fake.std_out.write_n]), "abc")
	fake.std_out.nb_err = .Unsupported
	testing.expect_value(t, wait.stream_set_nonblocking(out_s, true), wait.Error.Unsupported)

	// last_os_error_text.
	ebuf: [32]u8
	testing.expect_value(t, wait.last_os_error_text(ebuf[:]), "broken pipe")
}

@(test)
test_fake_wait_one :: proc(t: ^testing.T) {
	fake.register()
	_, reason, status := wait.wait_one({}, {.Readable}, 0)
	testing.expect(t, status == .Error && reason == .Invalid, "invalid source errors")

	h := fake.Handle{}
	src := fake.handle_source(&h)
	r, re, st := wait.wait_one(src, {.Readable}, 10)
	testing.expect(t, st == .Timeout && r == {} && re == .None, "idle times out")

	h.ready = {.Readable}
	r, re, st = wait.wait_one(src, {.Readable}, 10)
	testing.expect(t, st == .Ready && .Readable in r && re == .None, "readable ready")

	h = {ended = .Hangup}
	r, re, st = wait.wait_one(src, {.Readable}, 10)
	testing.expect(t, st == .Ready && re == .Hangup, "hangup reported")
}
