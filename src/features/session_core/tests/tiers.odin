package feature_session_core_tests

// Test fixture: holder_run and core_run in threads of this process on a
// private session dir under /tmp (sun_path is short), plus CLI helpers.
// The holder never starts a core of its own (TERM_HOLDER_NO_CORE=1): the
// test runner binary must never be re-executed as `libexec/term/core`.

import "core:fmt"
import "core:os"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:time"
import holder "../../holder"
import core ".."
import rt "../../session_runtime"
import proto "../../../../packages/session_wire"
import ipc "../../../../packages/ipc"
import wait "../../../../packages/wait"

Tiers :: struct {
	dir_buf:     [64]u8,
	dir:         string,
	hsock_buf:   [96]u8,
	hsock:       string,
	holder_th:   ^thread.Thread,
	core_th:     ^thread.Thread,
	holder_done: bool, // atomic
	core_done:   bool, // atomic
}

@(private = "file")
_seq: int

tiers_start :: proc() -> ^Tiers {
	t := new(Tiers)
	_seq += 1
	t.dir = fmt.bprintf(t.dir_buf[:], "/tmp/tsc-%d-%d", posix.getpid(), _seq)
	os.set_env(rt.SESSION_DIR_ENV, t.dir)
	os.set_env("TERM_HOLDER_NO_CORE", "1")
	os.set_env("TERM_HOLDER_GRACE_MS", "100")
	os.set_env("TERM_CORE_GRACE_MS", "100")
	buf: [64]u8
	_, _ = rt.session_dir(buf[:]) // creates the dir 0700
	t.hsock = fmt.bprintf(t.hsock_buf[:], "%s/h.%08x.sock", t.dir, u32(posix.getpid()) * 31 + u32(_seq))
	t.holder_th = thread.create_and_start_with_poly_data(t, proc(t: ^Tiers) {
		holder.holder_run(t.hsock)
		sync.atomic_store(&t.holder_done, true)
	})
	_wait_socket({t.dir, t.hsock[len(t.dir) + 1:]})
	tiers_core_start(t)
	return t
}

tiers_core_start :: proc(t: ^Tiers) {
	sync.atomic_store(&t.core_done, false)
	t.core_th = thread.create_and_start_with_poly_data(t, proc(t: ^Tiers) {
		core.core_run()
		sync.atomic_store(&t.core_done, true)
	})
	_wait_socket({t.dir, rt.CORE_SOCKET})
}

// tiers_core_restart_stop stops the core as SIGTERM does (a planned restart:
// the holder keeps every program, the next core restores the screens).
// kill -9 (the crash path) is covered by scripts/stress/session_tiers.py.
tiers_core_restart_stop :: proc(t: ^Tiers) {
	core.core_request_stop()
	_join(&t.core_th)
}

// tiers_stop kills what is left, then waits for the core to shut the holder
// down and remove the dir. false = a tier did not end on its own.
tiers_stop :: proc(t: ^Tiers) -> bool {
	// A core that already ended has nothing to kill, and a CLI link would
	// create the session dir again (rt.session_dir).
	if t.core_th != nil && !sync.atomic_load(&t.core_done) {
		ids: [64]u32
		for id in cli_list_ids(ids[:]) do cli_kill(id)
	}
	ok := _wait_flag(&t.core_done, 5000) && _wait_flag(&t.holder_done, 5000)
	if !ok {
		// Force full shutdown (never Handover: a holder with TERM_HOLDER_NO_CORE=1
		// and a live session has no idle deadline and would block _join forever).
		if t.core_th != nil && !sync.atomic_load(&t.core_done) {
			core.core_request_shutdown()
		}
		_join(&t.core_th)
		if t.holder_th != nil && !_wait_flag(&t.holder_done, 2000) {
			_holder_force_shutdown(t)
		}
	} else {
		_join(&t.core_th)
	}
	_join(&t.holder_th)
	cbuf: [64]u8
	copy(cbuf[:63], t.dir)
	gone := posix.access(cstring(raw_data(cbuf[:]))) != .OK
	free(t)
	return ok && gone
}

// _holder_force_shutdown dials t.hsock directly and sends GOODBYE(.Shutdown)
// so a holder left alive after a timed-out or crashed core always exits.
@(private = "file")
_holder_force_shutdown :: proc(t: ^Tiers) {
	at := ipc.Endpoint{t.dir, t.hsock[len(t.dir) + 1:]}
	set: wait.Poll_Set
	if wait.init(&set, 4) != .None do return
	defer wait.destroy(&set)
	link: ipc.Link
	if ipc.link_dial(&link, at, proto.holder(), u8(proto.Stream_Role.Core), &set, {backlog = 1 << 20}).kind != .None do return
	defer ipc.link_close(&link)
	b := [1]u8{u8(proto.Goodbye.Shutdown)}
	ipc.link_send(&link, proto.MSG_GOODBYE, 0, b[:])
	deadline := time.tick_now()._nsec + 3_000_000_000
	for time.tick_now()._nsec < deadline && !sync.atomic_load(&t.holder_done) {
		wait.wait(&set, min(deadline, time.tick_now()._nsec + 50_000_000))
		for _ in ipc.link_next(&link) {}
	}
}

@(private = "file")
_join :: proc(th: ^^thread.Thread) {
	if th^ == nil do return
	thread.join(th^)
	thread.destroy(th^)
	th^ = nil
}

@(private = "file")
_wait_flag :: proc(flag: ^bool, ms: int) -> bool {
	for _ in 0..<ms / 5 {
		if sync.atomic_load(flag) do return true
		time.sleep(5 * time.Millisecond)
	}
	return sync.atomic_load(flag)
}

@(private = "file")
_wait_socket :: proc(at: ipc.Endpoint) {
	for _ in 0..<1000 {
		if ipc.endpoint_alive(at) do return
		time.sleep(5 * time.Millisecond)
	}
}

contains :: proc(s, sub: string) -> bool {
	for i := 0; i + len(sub) <= len(s); i += 1 do if s[i:i + len(sub)] == sub do return true
	return false
}

pid_alive :: proc(pid: u32) -> bool {
	return pid > 0 && posix.kill(posix.pid_t(pid), posix.Signal(0)) == .OK
}
