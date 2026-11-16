package feature_session_core

// Image pixels for state-sync viewers (D10). A viewer asks by hash for the
// pixels its frames defined and it lacks (MSG_V_IMAGE_REQ); a local one
// (Image_Shm) gets each as a read-only anonymous shared memory fd. Requests
// wait on the attach while the connection's fd queue is full.

import "core:fmt"
import "core:sys/posix"
import ss "../../../packages/state_sync"
import ssb "../../../packages/state_sync/build"
import proto "../session_proto"
import shm "../../platform/shm"
import ipc "../../platform/ipc"

@(private = "file")
_PX_WAIT_MAX :: 4 * proto.IMAGE_REQ_MAX

// _pixels_want queues the hashes of one MSG_V_IMAGE_REQ; a malformed one is
// ignored, one past the queue's room is cut.
@(private)
_pixels_want :: proc(a: ^Core_Attach, body: []u8) {
	if len(body) == 0 || len(body) % 8 != 0 || len(body) / 8 > proto.IMAGE_REQ_MAX do return
	r := ipc.wire_reader(body)
	outer: for _ in 0 ..< len(body) / 8 {
		h := ipc.wr_u64(&r)
		if len(a.px_wait) >= _PX_WAIT_MAX do return
		for w in a.px_wait do if w == h do continue outer
		append(&a.px_wait, h)
	}
}

// _pixels_send answers what a waits for, oldest first, until the connection
// takes no more fds. Hashes the core no longer has are dropped: a newer
// define (or an undefine) reaches the viewer instead.
@(private)
_pixels_send :: proc(c: ^Core, s: ^Core_Session, a: ^Core_Attach) {
	if len(a.px_wait) == 0 do return
	if .Image_Shm not_in a.sync.caps {
		clear(&a.px_wait) // IMAGE_DATA for viewers without fds: not served yet
		return
	}
	done := 0
	defer remove_range(&a.px_wait, 0, done)
	for h in a.px_wait {
		px := ssb.frame_pixels(&s.sess.term, a.sync, h)
		if px == nil {
			done += 1
			continue
		}
		fd, ok := shm.shm_create(px)
		if !ok {
			fmt.eprintln("core: no shared memory for an image:", posix.errno())
			done += 1
			continue
		}
		b: [12]u8
		w := ipc.wire_writer(b[:])
		ipc.ww_u64(&w, h)
		ipc.ww_u32(&w, u32(len(px)))
		sent := ipc.server_stream_fd(&c.srv, a.peer, a.channel, proto.MSG_V_IMAGE_FD, fd, ipc.wire_bytes_written(&w))
		posix.close(fd) // the connection holds its own copy
		if !sent do return
		done += 1
	}
}
