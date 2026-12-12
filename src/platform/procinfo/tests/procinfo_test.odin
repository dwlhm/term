package platform_procinfo_tests

import "core:c"
import "core:sys/posix"
import "core:testing"
import "core:time"
import procinfo "../"

@(test)
test_procinfo_self_and_parent :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 5 * time.Second)
	pid := i32(posix.getpid())
	ppid, start_ns, ok := procinfo.proc_info(pid)
	testing.expect(t, ok, "proc_info(self) failed")
	testing.expectf(t, ppid == i32(posix.getppid()), "ppid mismatch: got %d, want %d", ppid, posix.getppid())
	testing.expect(t, start_ns > 0, "start_ns must be > 0")

	// Start time must be stable across multiple calls
	_, start_ns2, ok2 := procinfo.proc_info(pid)
	testing.expect(t, ok2, "second proc_info(self) failed")
	testing.expectf(t, start_ns == start_ns2, "start_ns not stable: %d vs %d", start_ns, start_ns2)
}

@(test)
test_procinfo_fork_child_and_ancestors :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	pipe_fd: [2]posix.FD
	res := posix.pipe(&pipe_fd)
	if !testing.expect(t, res == .OK, "posix.pipe failed") do return

	child_pid := posix.fork()
	if !testing.expect(t, child_pid >= 0, "posix.fork failed") {
		posix.close(pipe_fd[0]); posix.close(pipe_fd[1])
		return
	}

	if child_pid == 0 {
		posix.close(pipe_fd[1])
		b: [1]u8
		posix.read(pipe_fd[0], raw_data(b[:]), 1)
		posix.close(pipe_fd[0])
		posix._exit(0)
	}
	posix.close(pipe_fd[0])

	// Query live child ancestors
	buf: [16]procinfo.Proc_Id
	cnt := procinfo.proc_ancestors(i32(child_pid), buf[:])
	testing.expectf(t, cnt >= 2, "ancestors count too low: %d", cnt)
	testing.expectf(t, buf[0].pid == i32(child_pid), "buf[0] pid got %d, want child %d", buf[0].pid, child_pid)
	testing.expectf(t, buf[1].pid == i32(posix.getpid()), "buf[1] pid got %d, want self %d", buf[1].pid, posix.getpid())

	// Wake child and reap it
	posix.close(pipe_fd[1])
	status: c.int
	for posix.waitpid(child_pid, &status, {}) == -1 && posix.errno() == .EINTR {}

	// Query child after waitpid: must return ok = false
	_, _, ok_after := procinfo.proc_info(i32(child_pid))
	testing.expect(t, !ok_after, "proc_info on reaped process should return ok = false")
}

// A child that calls setsid leads a POSIX session of its own; once it is
// gone, nothing belongs to that session.
@(test)
test_procinfo_sid_of_a_session_leader :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	ready, hold: [2]posix.FD
	if !testing.expect(t, posix.pipe(&ready) == .OK && posix.pipe(&hold) == .OK, "pipes") do return
	self_sid, self_ok := procinfo.proc_sid(i32(posix.getpid()))
	testing.expect(t, self_ok && self_sid > 0, "proc_sid(self)")
	child := posix.fork()
	if !testing.expect(t, child >= 0, "fork") do return
	if child == 0 {
		posix.close(ready[0]); posix.close(hold[1])
		posix.setsid()
		b := [1]u8{'r'}
		posix.write(ready[1], raw_data(b[:]), 1)
		posix.read(hold[0], raw_data(b[:]), 1)
		posix._exit(0)
	}
	posix.close(ready[1]); posix.close(hold[0])
	b: [1]u8
	posix.read(ready[0], raw_data(b[:]), 1)
	sid, ok := procinfo.proc_sid(i32(child))
	testing.expectf(t, ok && sid == i32(child), "the leader's sid is its pid: got %d %v", sid, ok)
	testing.expect(t, sid != self_sid, "a session apart from the test's")
	testing.expect(t, procinfo.sid_has_members(i32(child)), "the leader belongs to its session")
	testing.expect(t, procinfo.sid_has_members(self_sid), "the test belongs to its own session")
	posix.close(hold[1])
	status: c.int
	for posix.waitpid(child, &status, {}) == -1 && posix.errno() == .EINTR {}
	posix.close(ready[0])
	testing.expect(t, !procinfo.sid_has_members(i32(child)), "nothing belongs to a session whose only process is gone")
	_, gone := procinfo.proc_sid(i32(child))
	testing.expect(t, !gone, "proc_sid of a reaped process")
}
