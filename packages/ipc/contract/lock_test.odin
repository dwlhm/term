package ipc_contract

// P51 (FM-6 H-I1, H-L1): endpoint lock (<socket>.lock). At most one server may
// own an endpoint at a time, even while the first has bound the socket but has
// not called listen() yet (H-I1). A process that dies without closing releases
// its lock through the OS so a new server can take over (H-L1).

import "core:c"
import "core:fmt"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"
import ipc "../"
import wait "../../wait"

@(private = "file")
_LOCK_EX :: c.int(2)
@(private = "file")
_LOCK_NB :: c.int(4)

when ODIN_OS == .Darwin {
	foreign import _lock_libc "system:System.framework"
} else {
	foreign import _lock_libc "system:c"
}
@(default_calling_convention = "c")
foreign _lock_libc {
	flock :: proc(fd: posix.FD, operation: c.int) -> c.int ---
}

@(private = "file")
_lock_file_path :: proc(at: ipc.Endpoint) -> string {
	return fmt.tprintf("%s/%s.lock", at.dir, at.name)
}

@(private = "file")
_raw_bind_only :: proc(at: ipc.Endpoint) -> posix.FD {
	addr := posix.sockaddr_un{sun_family = .UNIX}
	when ODIN_OS == .Darwin do addr.sun_len = c.uchar(size_of(posix.sockaddr_un))
	path := sock_path(at)
	if len(path) >= len(addr.sun_path) do return -1
	copy(addr.sun_path[:], path)
	fd := posix.socket(.UNIX, .STREAM)
	if fd < 0 do return -1
	if posix.bind(fd, (^posix.sockaddr)(&addr), size_of(addr)) != .OK {
		posix.close(fd)
		return -1
	}
	return fd
}

@(private = "file")
_raw_lock :: proc(at: ipc.Endpoint) -> posix.FD {
	fd := posix.open(cstr(_lock_file_path(at)), {.RDWR, .CREAT, .NOFOLLOW, .CLOEXEC}, {.IRUSR, .IWUSR})
	if fd < 0 do return -1
	if flock(fd, _LOCK_EX | _LOCK_NB) != 0 {
		posix.close(fd)
		return -1
	}
	return fd
}

// H-I1: Server A holds the endpoint lock and has bound the socket but has not
// called listen() yet (start phase). Server B must get .Already_Running and
// must never unlink Server A's socket.
@(test)
test_H_I1_P51_lock_protects_bound_socket_before_listen :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)
	dir := test_dir()
	defer test_dir_remove(dir)
	at := ipc.Endpoint{dir, "s"}
	lock_fd := _raw_lock(at)
	if !testing.expect(t, lock_fd >= 0, "Server A acquired lock") do return
	defer posix.close(lock_fd)
	sock_fd := _raw_bind_only(at)
	if !testing.expect(t, sock_fd >= 0, "Server A bound socket") do return
	defer posix.close(sock_fd)
	ino_a := inode(sock_path(at))
	if !testing.expect(t, ino_a != 0, "Server A socket has inode") do return

	set: wait.Poll_Set
	if !testing.expect_value(t, wait.init(&set, 8), wait.Error.None) do return
	defer wait.destroy(&set)
	srv_b: ipc.Server
	defer ipc.server_close(&srv_b)
	expect_kind(t, ipc.server_open(&srv_b, at, test_protocol(), &set), .Already_Running, "server B while A is starting")
	testing.expect_value(t, inode(sock_path(at)), ino_a)

	lnk_b: ipc.Link
	defer ipc.link_close(&lnk_b)
	expect_kind(t, ipc.link_listen(&lnk_b, at, link_protocol(), &set), .Already_Running, "link B while A is starting")
	testing.expect_value(t, inode(sock_path(at)), ino_a)
}

@(private = "file")
_fork_lock_holder :: proc(lock_c: cstring, addr: ^posix.sockaddr_un, ready_w, go_r: posix.FD) -> ! {
	fd := posix.open(lock_c, {.RDWR, .CREAT, .NOFOLLOW, .CLOEXEC}, {.IRUSR, .IWUSR})
	if fd < 0 || flock(fd, _LOCK_EX | _LOCK_NB) != 0 do posix._exit(2)
	sfd := posix.socket(.UNIX, .STREAM)
	if sfd < 0 || posix.bind(sfd, (^posix.sockaddr)(addr), size_of(addr^)) != .OK do posix._exit(3)
	b := u8(1)
	posix.write(ready_w, &b, 1)
	posix.read(go_r, &b, 1)
	posix._exit(0) // exit without closing lock fd or unlinking socket
}

@(private = "file")
_spawn_lock_child :: proc(at: ipc.Endpoint) -> (pid: posix.pid_t, ready_r, go_w: posix.FD, ok: bool) {
	lock_c := cstr(_lock_file_path(at))
	addr := posix.sockaddr_un{sun_family = .UNIX}
	when ODIN_OS == .Darwin do addr.sun_len = c.uchar(size_of(posix.sockaddr_un))
	copy(addr.sun_path[:], sock_path(at))
	ready, go_pipe: [2]posix.FD
	if posix.pipe(&ready) != .OK do return -1, -1, -1, false
	if posix.pipe(&go_pipe) != .OK {
		posix.close(ready[0]); posix.close(ready[1])
		return -1, -1, -1, false
	}
	pid = posix.fork()
	if pid < 0 {
		posix.close(ready[0]); posix.close(ready[1])
		posix.close(go_pipe[0]); posix.close(go_pipe[1])
		return -1, -1, -1, false
	}
	if pid == 0 {
		posix.close(ready[0])
		posix.close(go_pipe[1])
		_fork_lock_holder(lock_c, &addr, ready[1], go_pipe[0])
	}
	posix.close(ready[1])
	posix.close(go_pipe[0])
	return pid, ready[0], go_pipe[1], true
}

// H-L1: A child process acquires the endpoint lock (and binds the socket), then
// calls _exit without closing anything. The OS releases the lock so a new
// server succeeds at the same endpoint.
@(test)
test_H_L1_P51_dead_holder_releases_lock_on_exit :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)
	dir := test_dir()
	defer test_dir_remove(dir)
	at := ipc.Endpoint{dir, "s"}
	pid, ready_r, go_w, spawned := _spawn_lock_child(at)
	if !testing.expect(t, spawned, "spawn lock child") do return
	defer posix.close(ready_r)
	b: u8
	if !testing.expect(t, posix.read(ready_r, &b, 1) == 1, "child acquired lock") {
		posix.close(go_w)
		child_reap(pid)
		return
	}
	set: wait.Poll_Set
	if !testing.expect_value(t, wait.init(&set, 8), wait.Error.None) {
		posix.close(go_w)
		child_reap(pid)
		return
	}
	defer wait.destroy(&set)
	srv: ipc.Server
	defer ipc.server_close(&srv)
	expect_kind(t, ipc.server_open(&srv, at, test_protocol(), &set), .Already_Running, "while child holds lock")
	posix.close(go_w)
	status: c.int
	for posix.waitpid(pid, &status, {}) == -1 && posix.errno() == .EINTR {}
	expect_ok(t, ipc.server_open(&srv, at, test_protocol(), &set), "after child _exit without close")
}

@(private = "file")
_Race_Slot :: struct {
	at:    ipc.Endpoint,
	ready: ^int,
	go:    ^bool,
	set:   wait.Poll_Set,
	srv:   ipc.Server,
	err:   ipc.Error,
}

@(private = "file")
_race_open :: proc(r: ^_Race_Slot) {
	sync.atomic_add(r.ready, 1)
	for !sync.atomic_load(r.go) {}
	r.err = ipc.server_open(&r.srv, r.at, test_protocol(), &r.set)
}

@(private = "file")
_run_race_round :: proc(t: ^testing.T, at: ipc.Endpoint, round: int) -> bool {
	ready, go := 0, false
	a := _Race_Slot{at = at, ready = &ready, go = &go}
	b := _Race_Slot{at = at, ready = &ready, go = &go}
	if !testing.expect_value(t, wait.init(&a.set, 8), wait.Error.None) do return false
	defer wait.destroy(&a.set)
	if !testing.expect_value(t, wait.init(&b.set, 8), wait.Error.None) do return false
	defer wait.destroy(&b.set)
	defer ipc.server_close(&a.srv)
	defer ipc.server_close(&b.srv)
	th := thread.create_and_start_with_poly_data(&b, _race_open, context)
	for sync.atomic_load(&ready) < 1 {}
	sync.atomic_store(&go, true)
	a.err = ipc.server_open(&a.srv, a.at, test_protocol(), &a.set)
	thread.join(th)
	thread.destroy(th)
	a_ok, b_ok := a.err.kind == .None, b.err.kind == .None
	testing.expectf(t, a_ok != b_ok, "round %d: want exactly one winner, got a=%v b=%v", round, a.err.kind, b.err.kind)
	if a_ok do expect_kind(t, b.err, .Already_Running, "round loser b")
	if b_ok do expect_kind(t, a.err, .Already_Running, "round loser a")
	return true
}

@(test)
test_P51_H_I1_two_servers_race :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 30 * time.Second)
	dir := test_dir()
	defer test_dir_remove(dir)
	at := ipc.Endpoint{dir, "s"}
	for round in 0 ..< 50 {
		if !_run_race_round(t, at, round) do return
	}
}

@(test)
test_P51_unsafe_lock_file_is_refused :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)
	dir := test_dir()
	defer test_dir_remove(dir)
	set: wait.Poll_Set
	if !testing.expect_value(t, wait.init(&set, 8), wait.Error.None) do return
	defer wait.destroy(&set)
	at := ipc.Endpoint{dir, "sym"}
	target := fmt.tprintf("%s/target", dir)
	tfd := posix.open(cstr(target), {.RDWR, .CREAT, .CLOEXEC}, {.IRUSR, .IWUSR})
	if tfd >= 0 do posix.close(tfd)
	posix.symlink(cstr(target), cstr(_lock_file_path(at)))
	srv: ipc.Server
	defer ipc.server_close(&srv)
	expect_kind(t, ipc.server_open(&srv, at, test_protocol(), &set), .Unsafe_Path, "symlink lock file")

	at_perm := ipc.Endpoint{dir, "perm"}
	pfd := posix.open(cstr(_lock_file_path(at_perm)), {.RDWR, .CREAT, .CLOEXEC}, {.IRUSR, .IWUSR})
	if pfd >= 0 do posix.close(pfd)
	posix.chmod(cstr(_lock_file_path(at_perm)), {.IRUSR, .IWUSR, .IROTH})
	expect_kind(t, ipc.server_open(&srv, at_perm, test_protocol(), &set), .Unsafe_Path, "world-readable lock file")
}

@(test)
test_P51_cleanup_stale_removes_dead_socket_and_lock_only :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)
	dir := test_dir()
	defer test_dir_remove(dir)
	at := ipc.Endpoint{dir, "h.dead.sock"}
	pid, ready_r, go_w, spawned := _spawn_lock_child(at)
	if !testing.expect(t, spawned, "spawn lock child") do return
	defer posix.close(ready_r)
	b: u8
	if !testing.expect(t, posix.read(ready_r, &b, 1) == 1, "child acquired lock") {
		posix.close(go_w)
		child_reap(pid)
		return
	}
	// While child is alive, cleanup must refuse and leave both files intact.
	testing.expect(t, !ipc.endpoint_cleanup_stale(at), "live lock holder is not cleaned")
	testing.expect(t, inode(sock_path(at)) != 0, "live socket stays")
	testing.expect(t, inode(_lock_file_path(at)) != 0, "live lock stays")

	// Child exits without unlinking either file (like kill -9).
	posix.close(go_w)
	status: c.int
	for posix.waitpid(pid, &status, {}) == -1 && posix.errno() == .EINTR {}

	testing.expect(t, ipc.endpoint_cleanup_stale(at), "dead endpoint cleaned")
	testing.expect_value(t, inode(sock_path(at)), posix.ino_t(0))
	testing.expect_value(t, inode(_lock_file_path(at)), posix.ino_t(0))

	// Orphan .lock file alone is also cleaned.
	orphan := ipc.Endpoint{dir, "h.orphan.sock"}
	lfd := posix.open(cstr(_lock_file_path(orphan)), {.RDWR, .CREAT, .CLOEXEC}, {.IRUSR, .IWUSR})
	if lfd >= 0 do posix.close(lfd)
	testing.expect(t, inode(_lock_file_path(orphan)) != 0, "orphan lock exists")
	testing.expect(t, ipc.endpoint_cleanup_stale(orphan), "orphan lock cleaned")
	testing.expect_value(t, inode(_lock_file_path(orphan)), posix.ino_t(0))
}
