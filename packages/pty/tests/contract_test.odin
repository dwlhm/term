package pty_tests

// OS-independent contract tests against the fake driver: handle validity,
// read/write edge states (EOF, would_block, broken), close vs hangup,
// try_reap zeroing child, and no-signal-after-reap.

import "core:testing"
import wait "../../wait"
import wait_fake "../../wait/driver/fake"
import pty ".."
import fake "../driver/fake"

@(test)
test_fake_spawn_errors_and_invalid_handles :: proc(t: ^testing.T) {
	prev := fake.register_for_test()
	defer pty.register_for_test(prev)

	fake.state.spawn_err = .Invalid_Env
	p, c, err := pty.spawn({})
	testing.expect_value(t, err, pty.Pty_Error.Invalid_Env)
	testing.expect(t, !pty.pty_valid(p) && !pty.child_valid(c), "failed spawn must return zero handles")

	fake.state.spawn_err = .Exec_Failed
	p, c, err = pty.spawn({shell = "missing"})
	testing.expect_value(t, err, pty.Pty_Error.Exec_Failed)

	// Zero handles are safe no-ops / invalid responses even with no driver registered.
	pty.register_for_test(nil)
	pty.hangup(nil, nil)
	pty.close(nil)
	pty.child_close(nil)
	_, nr_reaped, nr_gone := pty.try_reap(nil)
	testing.expect(t, !nr_reaped && nr_gone, "try_reap(nil) reports gone")
	_ = fake.register_for_test()

	caps := pty.capabilities()
	testing.expect(t, .Int in caps.supported_signals && caps.raw_posix_signals, "fake caps")
	buf: [8]u8
	name_buf, cwd_buf: [16]u8
	n, eof, wb := pty.read({}, buf[:])
	testing.expect(t, n == 0 && eof && !wb, "read on zero Pty must report EOF")
	wn, wwb, broken := pty.write({}, buf[:1])
	testing.expect(t, wn == 0 && !wwb && broken, "write on zero Pty must report broken")
	testing.expect(t, !pty.set_size({}, 80, 24, 0, 0), "set_size on zero Pty")
	testing.expect_value(t, pty.foreground_pgid({}), u32(0))
	fpgid, fname, fcwd := pty.foreground_info({}, name_buf[:], cwd_buf[:])
	testing.expect(t, fpgid == 0 && fname == "" && fcwd == "", "foreground_info on zero Pty")
	testing.expect(t, !wait.source_valid(pty.wait_source({})), "zero Pty wait_source is invalid")
	sok, _ := pty.signal({}, nil, .Int)
	testing.expect(t, !sok, "signal(nil) refused")
	srok, _ := pty.signal_raw({}, nil, 15)
	testing.expect(t, !srok, "signal_raw(nil) refused")
	pty.close(nil)
	pty.close(&p)
	pty.hangup(nil, nil)
	pty.child_close(nil)
	pty.child_close(&c)
	_, reaped, gone := pty.try_reap(&c)
	testing.expect(t, !reaped && gone, "try_reap on zero Child reports gone")
}

@(test)
test_fake_read_write_eof_would_block_and_broken :: proc(t: ^testing.T) {
	prev := fake.register_for_test()
	defer pty.register_for_test(prev)

	p, c, err := pty.spawn({})
	if !testing.expect_value(t, err, pty.Pty_Error.None) do return
	testing.expect(t, pty.pty_valid(p) && pty.child_valid(c), "valid handles")
	testing.expect(t, wait.source_valid(pty.wait_source(p)), "valid wait_source")

	buf: [16]u8
	fake.state.read_data = transmute([]u8)string("hello")
	n, eof, wb := pty.read(p, buf[:])
	testing.expect(t, n == 5 && !eof && !wb && string(buf[:n]) == "hello", "read bytes")

	fake.state.read_block = true
	n, eof, wb = pty.read(p, buf[:])
	testing.expect(t, n == 0 && !eof && wb, "read would_block")

	fake.state.read_block = false
	fake.state.read_eof = true
	n, eof, wb = pty.read(p, buf[:])
	testing.expect(t, n == 0 && eof && !wb, "read eof")

	wn, wwb, broken := pty.write(p, transmute([]u8)string("in"))
	testing.expect(t, wn == 2 && !wwb && !broken && string(fake.state.written[:fake.state.written_n]) == "in", "write")

	// Filling the fake 64-byte write buffer reports would_block on next non-empty write.
	fill: [64]u8
	wn2, wwb2, broken2 := pty.write(p, fill[:])
	testing.expect(t, wn2 == 62 && !wwb2 && !broken2, "fill remaining write buffer")
	wn3, wwb3, broken3 := pty.write(p, transmute([]u8)string("z"))
	testing.expect(t, wn3 == 0 && wwb3 && !broken3, "full fake write buffer reports would_block")

	fake.state.write_block = true
	wn, wwb, broken = pty.write(p, transmute([]u8)string("x"))
	testing.expect(t, wn == 0 && wwb && !broken, "write would_block")

	fake.state.write_block = false
	fake.state.write_broken = true
	wn, wwb, broken = pty.write(p, transmute([]u8)string("x"))
	testing.expect(t, wn == 0 && !wwb && broken, "write broken")

	pty.close(&p)
	pty.close(&p) // idempotent
	testing.expect(t, !pty.pty_valid(p) && fake.state.closes == 1, "close zeroes Pty and runs once")
	pty.child_close(&c)
	testing.expect(t, !pty.child_valid(c), "child_close zeroes Child")
}

@(test)
test_fake_try_reap_zeroes_child_and_blocks_further_signals :: proc(t: ^testing.T) {
	prev := fake.register_for_test()
	defer pty.register_for_test(prev)

	p, c, err := pty.spawn({})
	if !testing.expect_value(t, err, pty.Pty_Error.None) do return

	ok, sup := pty.signal(p, &c, .Int)
	testing.expect(t, ok && sup && fake.state.signals == 1 && fake.state.last_sig == .Int, "signal while alive")
	ok, sup = pty.signal_raw(p, &c, 15)
	testing.expect(t, ok && sup && fake.state.signals == 2 && fake.state.last_raw_sig == 15, "signal_raw while alive")

	// Reap succeeds: child handle is zeroed.
	fake.state.reap_ready = true
	fake.state.reap_status = {kind = .Exited, code = 42}
	st, reaped, gone := pty.try_reap(&c)
	testing.expect(t, reaped && !gone && st.kind == .Exited && st.code == 42, "reap returns exit status")
	testing.expect(t, !pty.child_valid(c), "try_reap must zero Child")

	// Signalling a reaped Child must never reach the driver.
	ok, sup = pty.signal(p, &c, .Kill)
	testing.expect(t, !ok && sup && fake.state.signals == 2, "signal after reap must be refused")
	ok, sup = pty.signal_raw(p, &c, 9)
	testing.expect(t, !ok && sup && fake.state.signals == 2, "signal_raw after reap must be refused")

	// children_notify single owner & stop.
	tok := wait.Wake_Token{_raw = 99}
	testing.expect(t, !pty.children_notify({}), "zero token refused")
	testing.expect(t, pty.children_notify(tok), "first notify succeeds")
	testing.expect(t, !pty.children_notify(tok), "second notify refused while active")
	pty.children_notify_stop()
	testing.expect(t, pty.children_notify(tok), "notify succeeds again after stop")
	pty.children_notify_stop()

	pty.close(&p)
}

@(test)
test_fake_tty_from_stream_raw_and_size :: proc(t: ^testing.T) {
	wait_fake.register()
	prev := fake.register_for_test()
	defer pty.register_for_test(prev)

	// Zero Tty is safe and invalid.
	z: pty.Tty
	saved: pty.Tty_Saved
	testing.expect(t, !pty.tty_valid(z), "zero Tty invalid")
	testing.expect(t, !pty.tty_raw_enter(z, &saved), "raw enter on zero Tty fails")
	pty.tty_raw_exit(z, &saved)
	_, _, _, _, zok := pty.tty_size(z)
	testing.expect(t, !zok, "size on zero Tty fails")

	// Asymmetric streams: tty input + pipe output.
	wait_fake.std_in = {is_tty = true}
	wait_fake.std_out = {is_pipe = true}
	t_in, ok_in := pty.stdin_tty()
	testing.expect(t, ok_in && pty.tty_valid(t_in), "stdin_tty with tty in only")
	in_h, out_h := pty.tty_raw_handles(t_in)
	testing.expect(t, in_h != 0 && out_h == 0, "only input handle set")
	testing.expect(t, pty.tty_raw_enter(t_in, &saved) && saved.active, "raw enter succeeds")
	testing.expect(t, pty.tty_raw_enter(t_in, &saved) && fake.state.tty_raw_enters == 1, "raw enter idempotent")
	_, _, _, _, sok := pty.tty_size(t_in)
	testing.expect(t, !sok, "tty_size fails when out is not tty")
	pty.tty_raw_exit(t_in, &saved)
	pty.tty_raw_exit(t_in, &saved)
	testing.expect(t, !saved.active && fake.state.tty_raw_exits == 1, "raw exit idempotent")

	// Both sides tty: size works.
	wait_fake.std_out = {is_tty = true}
	fake.state.last_cols, fake.state.last_rows = 120, 40
	t_both, ok_both := pty.stdin_tty()
	testing.expect(t, ok_both, "both tty")
	cols, rows, _, _, ok_sz := pty.tty_size(t_both)
	testing.expect(t, ok_sz && cols == 120 && rows == 40, "tty_size returns fake size")
}
