package feature_session

// Image pixels of a state-sync session (D10): after frames are applied the
// viewer asks the core for the pixels its defines need and it lacks; a local
// viewer gets them as read-only shm fds (session_inbox_push_fd), mapped here,
// any other as chunks on the attach stream (_sync_pixel_chunk). Either way
// the cell storage keeps them while a define needs them.

import "core:fmt"
import "core:sys/posix"
import cells "../../../packages/state_sync/cells"
import wire "../../../packages/state_sync/wire"
import proto "../../../packages/session_wire"
import shm "../../platform/shm"

// _sync_pixels takes the mailbox's fds, then asks for what is still missing;
// shown = pixels were taken in (an image may show now).
@(private)
_sync_pixels :: proc(sess: ^Terminal_Session) -> (shown: bool) {
	fds: [SESSION_INBOX_FDS]Inbox_Fd
	n := _inbox_take_fds(sess, &fds)
	for in_fd in fds[:n] {
		defer posix.close(in_fd.fd) // a mapping outlives its fd
		if sess.sync == nil do continue
		bytes, ok := shm.shm_map_read(in_fd.fd, int(in_fd.size))
		if !ok {
			fmt.eprintln("session: image pixels did not map")
			continue
		}
		delete_key(&sess.sync.px_asked, in_fd.hash)
		if cells.cells_add_pixels(&sess.sync.cm, in_fd.hash, {bytes = bytes, mapped = true}) do shown = true // false: released already
	}
	if sess.sync == nil do return
	if sess.sync.px_shown do shown = true
	sess.sync.px_shown = false
	if !sess.pixel_requests_paused do _sync_ask_pixels(sess)
	return
}

// _sync_pixel_chunk adds one streamed chunk. Chunks of a hash come in order
// from offset 0; a first chunk is taken only for a wanted hash of its size,
// anything out of order drops what was gathered.
@(private)
_sync_pixel_chunk :: proc(sess: ^Terminal_Session, c: wire.Pixel_Chunk) {
	s := sess.sync
	if c.offset == 0 {
		size, wanted := cells.cells_pixel_size(&s.cm, c.hash)
		clear(&s.part)
		s.part_hash = 0
		if !wanted || size != int(c.total) do return
		s.part_hash = c.hash
		reserve(&s.part, size)
	} else if c.hash != s.part_hash || int(c.offset) != len(s.part) {
		clear(&s.part)
		s.part_hash = 0
		return
	}
	append(&s.part, ..c.bytes)
	if len(s.part) < int(c.total) do return
	whole := s.part[:] // the store owns it now (sess.allocator, as cells_init was given)
	s.part = make([dynamic]u8, sess.allocator)
	s.part_hash = 0
	delete_key(&s.px_asked, c.hash)
	if cells.cells_add_pixels(&s.cm, c.hash, {bytes = whole}) do s.px_shown = true
}

// _sync_ask_pixels asks once for every hash the defines need, the cell
// storage lacks and no request is out for; requests for hashes no define
// needs any more are forgotten.
@(private = "file")
_sync_ask_pixels :: proc(sess: ^Terminal_Session) {
	s := sess.sync
	wanted := make([dynamic]u64, context.temp_allocator)
	cells.cells_pixels_wanted(&s.cm, &wanted)
	if len(wanted) == 0 && len(s.px_asked) == 0 do return
	still := make(map[u64]bool, len(wanted), context.temp_allocator)
	ask := make([dynamic]u64, 0, len(wanted), context.temp_allocator)
	for h in wanted {
		still[h] = true
		if !s.px_asked[h] && !_has(ask[:], h) do append(&ask, h)
	}
	gone := make([dynamic]u64, context.temp_allocator)
	for h in s.px_asked do if !still[h] do append(&gone, h)
	for h in gone do delete_key(&s.px_asked, h)
	if sess.link.image_req == nil do return
	for i := 0; i < len(ask); i += proto.IMAGE_REQ_MAX {
		batch := ask[i:min(i + proto.IMAGE_REQ_MAX, len(ask))]
		sess.link.image_req(sess.link.user, batch)
		for h in batch do s.px_asked[h] = true
	}
}

@(private = "file")
_has :: proc(hs: []u64, h: u64) -> bool {
	for x in hs do if x == h do return true
	return false
}
