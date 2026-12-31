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
	remote:    bool, // narrow only: the connection became an inbound bridge's
}

// session_endpoint: core.sock in the session dir, or the socket of the peer
// this process links to (session_link_peer); the dir lives in buf.
session_endpoint :: proc(buf: []u8) -> (ipc.Endpoint, ipc.Error) {
	return session_endpoint_peer(buf, session_peer())
}

// session_endpoint_peer: core.sock in the session dir for peer "", else
// peers/<peer>.sock, whatever session_link_peer chose; the paths live in buf.
session_endpoint_peer :: proc(buf: []u8, peer: string) -> (ipc.Endpoint, ipc.Error) {
	if peer != "" {
		if problem := peer_name_problem(peer); problem != "" do return {}, {kind = .Unsafe_Path, reason = problem}
	}
	dir, err := session_dir(buf)
	if err.kind != .None || peer == "" do return {dir, CORE_SOCKET}, err
	return _peer_endpoint(buf, dir, peer)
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
	return session_open_peer(c, role, session_peer(), start)
}

// session_open_peer: session_open aimed at peer ("" = this machine's core),
// whatever session_link_peer chose, so one process can hold links to several
// cores (Term.app shows local and peer sessions side by side). A peer's
// core is never started.
session_open_peer :: proc(c: ^ipc.Client, role: proto.Stream_Role, peer: string, start := true) -> ipc.Error {
	dir_buf, log_buf: [256]u8
	exe_buf: [1024]u8
	at, err := session_endpoint_peer(dir_buf[:], peer)
	if err.kind != .None do return err
	// A viewer takes image pixels as fds (state sync, Image_Shm); nobody else takes any.
	// Local Derived tiers (term-history) are exempt from idle_ms so idle core stays at 0 Hz.
	keepalive := 0 if role == .Derived && peer == "" else proto.SESSION_KEEPALIVE_MS
	opts := ipc.Client_Opts{role = u8(role), accept_fds = role == .Viewer, keepalive_ms = keepalive}
	if start && peer == "" {
		if core_exe := tier_exe(exe_buf[:], TIER_CORE_ARGV0); core_exe != "" {
			opts.start = {TIER_CORE_ARGV0}
			opts.start_self = true
			opts.start_exe = core_exe
			log, log_err := log_path(log_buf[:], CORE_LOG)
			if log_err.kind != .None do return log_err
			opts.log = log
		}
	}
	return ipc.client_open(c, at, proto.session(), opts)
}

// error_text: what a person reads when the session link fails.
error_text :: proc(err: ipc.Error) -> string {
	return error_text_peer(err, session_peer())
}

// error_text_peer: error_text for a link aimed at peer ("" = the local core).
error_text_peer :: proc(err: ipc.Error, peer: string) -> string {
	#partial switch err.kind {
	case .No_Server:
		if peer != "" do return fmt.tprintf("no link to peer %s", peer)
		return "no session is running"
	case .Permission_Denied:
		base := err.reason if err.reason != "" else ipc.error_message(err)
		return fmt.tprintf("%s (blocked by sandbox?)", base)
	case .Timeout:       return "the session core did not answer"
	case .Closed:        return "the session core went away"
	case .Start_Failed:  return "cannot start the session core (see ~/.local/state/term/core.log)"
	case .Handshake:     return "the session core did not complete the handshake (is it from another term build?)"
	}
	return err.reason if err.reason != "" else ipc.error_message(err)
}
