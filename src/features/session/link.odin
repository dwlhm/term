package feature_session

// A session's transport. A Terminal_Session never owns its program: the
// viewer's link goes to the core, the core's link goes to the holder. The
// link owner keeps Session_Info current (from core rows or holder PROC_INFO)
// and, on the viewer, pushes program output into the inbox from its IO thread.

import "core:sync"
import "core:sys/posix"
import byte_ring "../../core/byte_ring"
import extension "../../../packages/vt/extension"
import grid "../../../packages/vt/grid"
import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"

// One credit window plus one chunk: the sender never has more in flight.
SESSION_INBOX_BYTES :: ipc.STREAM_WINDOW + ipc.STREAM_DATA_CHUNK

Session_Link :: struct {
	write:       proc(user: rawptr, data: []u8), // bytes for the program: the core's go to it, a viewer's are typed (Raw_Input)
	resize:      proc(user: rawptr, size: proto.Size_Msg),
	consumed:    proc(user: rawptr, n: int), // output bytes the Terminal took (flow-control credit); may be nil
	frame_ack:   proc(user: rawptr, seq: u64), // a state-sync frame was applied; may be nil
	history_req: proc(user: rawptr, from, to: i64), // ask for state-sync history lines [from, to); may be nil
	event:       proc(user: rawptr, msg: []u8), // one encoded state-sync input (MSG_V_EVENT); may be nil
	image_req:   proc(user: rawptr, hashes: []u64), // ask for state-sync image pixels (≤ proto.IMAGE_REQ_MAX); may be nil
	on_osc_133:  proc(user: rawptr, payload: string), // OSC 133 marker in stream order; may be nil
	on_osc_7501: proc(user: rawptr, status: extension.Program_Status), // OSC 7501 report in stream order; may be nil
	on_e2e_pair: proc(user: rawptr, public: [extension.E2E_PUBLIC_SIZE]u8), // OSC 8401 pair key, safe signal only; may be nil
	on_clear:    proc(user: rawptr, mode: int), // CSI 3 J / clear; may be nil
	on_alt_screen: proc(user: rawptr, enter: bool), // alternate screen enter/exit; may be nil
	on_retire_row: proc(user: rawptr, row: ^grid.Row, line: i64), // row retired to scrollback; may be nil
	user:        rawptr,
}

Session_Info :: struct {
	pid:       i32,
	pgid:      i32,
	alive:     bool,
	exit_code: int,
	name_buf:  [64]u8,
	name_len:  int,
	cwd_buf:   [512]u8,
	cwd_len:   int,
}

Session_Inbox :: struct {
	ring:  byte_ring.Byte_Ring,
	mutex: sync.Mutex,
	fds:   [SESSION_INBOX_FDS]Inbox_Fd, // image pixels as shm fds (state sync), owned until drained
	fds_len: int,
}

SESSION_INBOX_FDS :: 16

// Inbox_Fd: the pixels of hash, size bytes, in a read-only shm object.
Inbox_Fd :: struct {
	hash: u64,
	size: u32,
	fd:   posix.FD,
}

// session_inbox_push_fd is called by the link's IO thread and takes fd over:
// a full mailbox closes it (the viewer asks for those pixels again later).
session_inbox_push_fd :: proc(sess: ^Terminal_Session, in_fd: Inbox_Fd) {
	sync.mutex_lock(&sess.inbox.mutex)
	defer sync.mutex_unlock(&sess.inbox.mutex)
	if sess.inbox.fds_len == SESSION_INBOX_FDS {
		posix.close(in_fd.fd)
		return
	}
	sess.inbox.fds[sess.inbox.fds_len] = in_fd
	sess.inbox.fds_len += 1
}

// _inbox_take_fds moves the mailbox's fds to out (the caller closes them).
@(private)
_inbox_take_fds :: proc(sess: ^Terminal_Session, out: ^[SESSION_INBOX_FDS]Inbox_Fd) -> int {
	sync.mutex_lock(&sess.inbox.mutex)
	defer sync.mutex_unlock(&sess.inbox.mutex)
	n := sess.inbox.fds_len
	copy(out[:n], sess.inbox.fds[:n])
	sess.inbox.fds_len = 0
	return n
}

// session_inbox_push is called by the link's IO thread. false = no room
// (the sender exceeded its credit: a protocol error on the link).
session_inbox_push :: proc(sess: ^Terminal_Session, bytes: []u8) -> bool {
	sync.mutex_lock(&sess.inbox.mutex)
	defer sync.mutex_unlock(&sess.inbox.mutex)
	return byte_ring.ring_push(&sess.inbox.ring, bytes)
}

session_inbox_pending :: proc(sess: ^Terminal_Session) -> bool {
	sync.mutex_lock(&sess.inbox.mutex)
	defer sync.mutex_unlock(&sess.inbox.mutex)
	return sess.inbox.ring.len > 0 || sess.inbox.fds_len > 0
}

@(private)
_inbox_pop :: proc(sess: ^Terminal_Session, out: []u8) -> int {
	sync.mutex_lock(&sess.inbox.mutex)
	defer sync.mutex_unlock(&sess.inbox.mutex)
	return byte_ring.ring_pop(&sess.inbox.ring, out)
}

session_set_info :: proc(sess: ^Terminal_Session, pid, pgid: i32, alive: bool, exit_code: int, name, cwd: string) {
	if sess == nil do return
	sess.info.pid, sess.info.pgid, sess.info.alive, sess.info.exit_code = pid, pgid, alive, exit_code
	sess.info.name_len = copy(sess.info.name_buf[:], name)
	sess.info.cwd_len = copy(sess.info.cwd_buf[:], cwd)
}

session_process_name :: proc(sess: ^Terminal_Session) -> string {
	return string(sess.info.name_buf[:sess.info.name_len]) if sess != nil else ""
}

session_process_cwd :: proc(sess: ^Terminal_Session) -> string {
	return string(sess.info.cwd_buf[:sess.info.cwd_len]) if sess != nil else ""
}

// Session_Provider starts and ends the programs behind panes. The viewer's
// provider is the session client (programs run in the core); tests use a
// local one. release(kill = false) leaves the program running in the background.
Session_Provider :: struct {
	spawn:   proc(user: rawptr, config: Session_Config) -> ^Terminal_Session,
	release: proc(user: rawptr, sess: ^Terminal_Session, kill: bool),
	user:    rawptr,
}

session_provider_release :: proc(p: ^Session_Provider, sess: ^Terminal_Session, kill: bool) {
	if sess == nil do return
	if p.release != nil do p.release(p.user, sess, kill)
	else do session_destroy(sess)
}
