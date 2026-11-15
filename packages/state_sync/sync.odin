package state_sync

// Attach_Sync: the core's memory of one attach, so a frame carries only what
// this client lacks (D2) and a slow client jumps to the newest state instead
// of queueing (D3). Frames go out in order, so each one starts from the frame
// sent before it (base_seq); a client that misses one answers .Stale_Frame and
// the core starts a new epoch (sync_new_epoch).

import "core:mem"

MAX_STYLES   :: 4096 // style ids per attach; a full table starts a new epoch (D5)
MAX_INFLIGHT :: 1    // the core holds frames back once more than this many are unacknowledged

Sent_Key :: struct {
	grid: Grid_Id,
	line: Line,
}

Attach_Sync :: struct {
	caps:       Caps,
	budget:     History_Budget,
	epoch:      Epoch,
	last_seq:   Seq, // the newest frame sent
	acked:      Seq, // the newest frame the client acknowledged
	full:       bool, // the next frame starts a new epoch
	layout_gen: u32,  // the grid's layout_gen the client's rows belong to
	alt_screen: bool,
	rows, cols: u16,
	cursor:     Cursor,
	hints:      Ui_Hints,
	sent:       map[Sent_Key]u64, // line → gen the client holds
	styles:     map[Style]u16,    // style → id defined for this client
	links:      map[u16]bool,     // core OSC 8 ids this client has a Link_Define for
	allocator:  mem.Allocator,
}

sync_init :: proc(s: ^Attach_Sync, caps: Caps, budget: History_Budget, allocator := context.allocator) -> Error {
	s^ = {caps = caps, budget = budget, full = true, allocator = allocator}
	s.sent = make(map[Sent_Key]u64, allocator)
	s.styles = make(map[Style]u16, allocator)
	s.links = make(map[u16]bool, allocator)
	return .None
}

sync_destroy :: proc(s: ^Attach_Sync) {
	delete(s.sent)
	delete(s.styles)
	delete(s.links)
	s^ = {}
}

// sync_may_send: the core may build a frame now (at most MAX_INFLIGHT + 1 unacknowledged).
sync_may_send :: proc(s: ^Attach_Sync) -> (bool, Error) {
	return s.last_seq - s.acked <= MAX_INFLIGHT, .None
}

// sync_ack records the client's FRAME_ACK; .Unknown_Seq for a seq never sent.
sync_ack :: proc(s: ^Attach_Sync, seq: Seq) -> Error {
	if seq == 0 || seq > s.last_seq do return .Unknown_Seq
	s.acked = max(s.acked, seq)
	return .None
}

// sync_new_epoch forgets what the client holds: the next frame sends every
// visible row and defines its styles and links again.
sync_new_epoch :: proc(s: ^Attach_Sync) -> Error {
	s.full = true
	return .None
}

// sync_forget clears the per-epoch tables when a new epoch starts.
sync_forget :: proc(s: ^Attach_Sync) {
	clear(&s.sent)
	clear(&s.styles)
	clear(&s.links)
}
