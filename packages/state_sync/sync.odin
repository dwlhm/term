package state_sync

// Attach_Sync: the core's memory of one attach, so a frame carries only what
// this client lacks (D2) and a slow client jumps to the newest state instead
// of queueing (D3).

import "core:mem"

MAX_STYLES   :: 4096 // style ids per attach; a full table starts a new epoch (D5)
MAX_INFLIGHT :: 1    // frames sent and not yet acknowledged before the core holds off

Sent_Key :: struct {
	grid: Grid_Id,
	line: Line,
}

Attach_Sync :: struct {
	caps:      Caps,
	budget:    History_Budget,
	epoch:     Epoch,
	last_seq:  Seq, // the newest frame sent
	acked:     Seq, // the newest frame the client acknowledged
	sent:      map[Sent_Key]u64, // line → gen the client holds
	styles:    map[Style]u16,
	links:     map[string]u16,
	next_link: u16,
	dirty:     bool, // state changed while a frame was held back
	allocator: mem.Allocator,
}

sync_init :: proc(s: ^Attach_Sync, caps: Caps, budget: History_Budget, allocator := context.allocator) -> Error {
	return .Not_Implemented
}

sync_destroy :: proc(s: ^Attach_Sync) {
}

// sync_may_send: the core may build a frame now (≤ MAX_INFLIGHT unacknowledged).
sync_may_send :: proc(s: ^Attach_Sync) -> (bool, Error) {
	return false, .Not_Implemented
}

// sync_ack records the client's FRAME_ACK; .Unknown_Seq for a seq never sent.
sync_ack :: proc(s: ^Attach_Sync, seq: Seq) -> Error {
	return .Not_Implemented
}

// sync_new_epoch forgets what the client holds: the next frame sends every
// visible row and defines its styles and links again.
sync_new_epoch :: proc(s: ^Attach_Sync) -> Error {
	return .Not_Implemented
}
