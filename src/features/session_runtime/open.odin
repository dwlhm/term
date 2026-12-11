package feature_session_runtime

// Opening the session link: the core's endpoint in the session dir, and an
// ipc.Client that starts a core (`libexec/term/core`) when none runs.

import "core:fmt"
import ipc "../../../packages/ipc"
import proto "../../../packages/session_wire"

CORE_SOCKET    :: "core.sock"
CORE_LOG       :: "core.log"
HISTORY_SOCKET :: "history.sock"
HISTORY_LOG    :: "history.log"
// AUDIT_LOG: grant decisions as JSON lines (Audit_Entry); at 1 MiB it moves to AUDIT_LOG_OLD.
AUDIT_LOG     :: "audit.jsonl"
AUDIT_LOG_OLD :: "audit.jsonl.1"

Audit_Entry :: struct {
	ts:        i64, // unix ms
	event:     string,
	client:    u32,
	principal: string,
	kind:      u8,
	class:     string,
	session:   u32,
	target:    u32,
	pid:       i32,
	reason:    string,
	auth:      string, // guest start only: the CLI's claim ("touchid"|"password"|"none")
	remote:    bool, // narrow only: the connection became an inbound bridge's
	name:      string, // pair only: the named grant being paired
	ok:        bool, // pair only: the owner's confirmation result
}

// session_endpoint: core.sock in the session dir, or the socket of the peer
// this process links to (session_link_peer); the dir lives in buf.
session_endpoint :: proc(buf: []u8) -> (ipc.Endpoint, ipc.Error) {
	dir, err := session_dir(buf)
	if err.kind != .None || session_peer() == "" do return {dir, CORE_SOCKET}, err
	return _peer_endpoint(buf, dir)
}

// history_endpoint: history.sock in the session dir; the dir lives in buf.
// .No_Server under a peer link, which reaches the peer's core.sock alone.
history_endpoint :: proc(buf: []u8) -> (ipc.Endpoint, ipc.Error) {
	if peer := session_peer(); peer != "" {
		return {}, {kind = .No_Server, reason = fmt.tprintf("the history tier of peer %s is not linked", peer)}
	}
	dir, err := session_dir(buf)
	return {dir, HISTORY_SOCKET}, err
}

// session_open connects c to the session core with role; start = start a
// core when none runs and some file runs the core tier (tier_exe), otherwise
// .No_Server. A peer's core is never started from here.
session_open :: proc(c: ^ipc.Client, role: proto.Stream_Role, start := true) -> ipc.Error {
	dir_buf, log_buf: [256]u8
	exe_buf: [1024]u8
	at, err := session_endpoint(dir_buf[:])
	if err.kind != .None do return err
	// A viewer takes image pixels as fds (state sync, Image_Shm); nobody else takes any.
	opts := ipc.Client_Opts{role = u8(role), accept_fds = role == .Viewer, keepalive_ms = proto.SESSION_KEEPALIVE_MS}
	if start {
		if core_exe := tier_exe(exe_buf[:], TIER_CORE_ARGV0); session_starts_core(core_exe) {
			opts.start = {TIER_CORE_ARGV0}
			opts.start_self = true
			opts.start_exe = core_exe
			opts.log = log_path(log_buf[:], CORE_LOG)
		}
	}
	return ipc.client_open(c, at, proto.session(), opts)
}

// session_starts_core: whether a link that may start a core starts one from
// core_exe (tier_exe; "" = no file runs the core tier). A peer's core is
// another machine's: a link to it never starts one here (docs/SPEC.md §3.4).
session_starts_core :: proc(core_exe: string) -> bool {
	return core_exe != "" && session_peer() == ""
}

// error_text: what a person reads when the session link fails.
error_text :: proc(err: ipc.Error) -> string {
	#partial switch err.kind {
	case .No_Server:
		if peer := session_peer(); peer != "" do return fmt.tprintf("no link to peer %s", peer)
		return "no session is running"
	case .Timeout:       return "the session core did not answer"
	case .Closed:        return "the session core went away"
	case .Start_Failed:  return "cannot start the session core (see $TMPDIR/term-<uid>/core.log)"
	case .Handshake:     return "the session core did not complete the handshake (is it from another term build?)"
	}
	return err.reason if err.reason != "" else ipc.error_message(err)
}
