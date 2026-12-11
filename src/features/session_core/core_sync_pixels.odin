package feature_session_core

// Image pixels for state-sync viewers (D10). A viewer asks by hash for the
// pixels its frames defined and it lacks (MSG_V_IMAGE_REQ); a local one
// (Image_Shm) gets each as a read-only anonymous shared memory fd, waiting
// while the connection's fd queue is full. Any other gets them in chunks on
// its attach stream at low priority: only while little is queued there, so
// frames never meet a full queue.

import "core:fmt"
import "core:sys/posix"
import ss "../../../packages/state_sync"
import wire "../../../packages/state_sync/wire"
import ssb "../../../packages/state_sync/build"
import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"

@(private = "file")
_PX_WAIT_MAX :: 4 * proto.IMAGE_REQ_MAX

// _PX_STREAM_ROOM: chunks go out only while less than this is queued on the
// attach stream, leaving the rest of STREAM_MAX_PENDING to frames.
@(private = "file")
_PX_STREAM_ROOM :: ipc.STREAM_MAX_PENDING / 4

// _pixels_want queues the hashes of one MSG_V_IMAGE_REQ; a malformed one is
// ignored, one past the queue's room is cut.
@(private)
_pixels_want :: proc(a: ^Core_Attach, body: []u8) {
	if len(body) == 0 || len(body) % 8 != 0 || len(body) / 8 > proto.IMAGE_REQ_MAX do return
	r := codec.wire_reader(body)
	outer: for _ in 0 ..< len(body) / 8 {
		h := codec.wr_u64(&r)
		if len(a.px_wait) >= _PX_WAIT_MAX do return
		for w in a.px_wait do if w == h do continue outer
		append(&a.px_wait, h)
	}
}

// _pixels_send answers what a waits for, oldest first, until the connection
// takes no more fds. Hashes the core no longer has are dropped: a newer
// define (or an undefine) reaches the viewer instead.
@(private)
_pixels_send :: proc(c: ^Core, s: ^Core_Session, a: ^Core_Attach, sync: ^ss.Attach_Sync) {
	if len(a.px_wait) == 0 do return
	if .Image_Shm in sync.caps do _pixels_fds(c, s, a, sync)
	else do _pixels_stream(c, s, a, sync)
}

@(private = "file")
_pixels_fds :: proc(c: ^Core, s: ^Core_Session, a: ^Core_Attach, sync: ^ss.Attach_Sync) {
	done := 0
	defer remove_range(&a.px_wait, 0, done)
	for h in a.px_wait {
		px := ssb.frame_pixels(&s.sess.term, sync, h)
		if px == nil {
			pixel_cache_drop(&s.px_cache, h)
			done += 1
			continue
		}
		fd, borrowed, ok := pixel_cache_get(&s.px_cache, h, px)
		if !ok {
			fmt.eprintln("core: no shared memory for an image:", posix.errno())
			done += 1
			continue
		}
		defer if !borrowed do posix.close(fd)
		b: [12]u8
		w := codec.wire_writer(b[:])
		codec.ww_u64(&w, h)
		codec.ww_u32(&w, u32(len(px)))
		sent := ipc.server_stream_fd(&c.srv, a.peer, a.channel, proto.MSG_V_IMAGE_FD, fd, codec.wire_bytes_written(&w))
		if !sent do return
		done += 1
	}
}

// _pixels_stream sends chunks of the oldest waiting hash, then the next,
// while the attach stream has room. A hash whose image changed meanwhile is
// dropped mid-way; the viewer forgets what it got of it.
@(private = "file")
_pixels_stream :: proc(c: ^Core, s: ^Core_Session, a: ^Core_Attach, sync: ^ss.Attach_Sync) {
	for len(a.px_wait) > 0 && ipc.server_stream_pending(&c.srv, a.peer, a.channel) < _PX_STREAM_ROOM {
		h := a.px_wait[0]
		px := ssb.frame_pixels(&s.sess.term, sync, h)
		if px == nil || a.px_off >= len(px) {
			ordered_remove(&a.px_wait, 0)
			a.px_off = 0
			continue
		}
		n := min(wire.PIXEL_CHUNK, len(px) - a.px_off)
		clear(&c.frame_out)
		at := wire.begin_message(&c.frame_out)
		wire.encode_pixels({hash = h, total = u32(len(px)), offset = u32(a.px_off), bytes = px[a.px_off:][:n]}, &c.frame_out)
		wire.end_message(&c.frame_out, at)
		if !ipc.server_stream_data(&c.srv, a.peer, a.channel, c.frame_out[:]) {
			_ = ss.sync_lost(sync) // the backlog went: as for a frame (core_attach_frame)
			a.px_off = 0                  // and with it the chunks sent so far
			return
		}
		a.px_off += n
	}
}
