package platform_ipc_contract

// Peer PID verification:
// 1) Client connecting from the same process has Peer_Joined.pid == getpid().
// 2) Client connecting from a forked child process has Peer_Joined.pid == child pid.

import "core:c"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:time"
import ipc "../"

@(private = "file")
_Peer_Collector :: struct {
	joined_pid:  i32,
	have_joined: bool,
}

@(private = "file")
_peer_pid_event :: proc(o: ^Owner, ev: ipc.Server_Event) {
	c := (^_Peer_Collector)(o.data)
	#partial switch e in ev {
	case ipc.Peer_Joined:
		c.joined_pid = e.pid
		c.have_joined = true
	case ipc.Request:
		echo(o, ev)
	}
}

@(test)
test_peer_pid_same_process :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	dir := test_dir()
	defer test_dir_remove(dir)
	collector: _Peer_Collector
	o := Owner{data = &collector, handle = _peer_pid_event}
	if !owner_open(t, &o, {dir, "s"}) do return
	defer owner_close(&o)

	client: ipc.Client
	if !open_client(t, &client, {dir, "s"}) do return
	defer ipc.client_close(&client)

	ping(t, &client, 1)
	testing.expect(t, collector.have_joined, "peer did not join")
	testing.expectf(t, collector.joined_pid == i32(posix.getpid()), "pid mismatch: got %d, want %d", collector.joined_pid, posix.getpid())
}

@(test)
test_peer_pid_forked_child :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	dir := test_dir()
	defer test_dir_remove(dir)
	collector: _Peer_Collector
	o := Owner{data = &collector, handle = _peer_pid_event}
	if !owner_open(t, &o, {dir, "s"}) do return
	defer owner_close(&o)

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
		c: ipc.Client
		if ipc.client_open(&c, {dir, "s"}, test_protocol(), {role = TEST_ROLE_CLIENT}).kind == .None {
			buf := u32le_bytes(42)
			_, _ = ipc.client_call(&c, TEST_PING, buf[:])
			ipc.client_close(&c)
		}
		b: [1]u8
		posix.read(pipe_fd[0], raw_data(b[:]), 1)
		posix.close(pipe_fd[0])
		posix._exit(0)
	}
	posix.close(pipe_fd[0])

	joined := wait_until(5000, proc(p: rawptr) -> bool {
		return (^_Peer_Collector)(p).have_joined
	}, &collector)
	testing.expect(t, joined, "child peer did not join")
	testing.expectf(t, collector.joined_pid == i32(child_pid), "child pid mismatch: got %d, want child %d", collector.joined_pid, child_pid)

	posix.close(pipe_fd[1])
	status: c.int
	for posix.waitpid(child_pid, &status, {}) == -1 && posix.errno() == .EINTR {}
}
