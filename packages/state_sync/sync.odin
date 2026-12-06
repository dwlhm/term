package state_sync

// Attach_Sync: the core's memory of one attach, so a frame carries only what
// this client lacks (D2) and a slow client jumps to the newest state instead
// of queueing (D3). Frames go out in order, so each one starts from the frame
// sent before it (base_seq); a client that misses one answers .Stale_Frame and
// the core starts a new epoch (sync_new_epoch).

import "core:mem"

MAX_STYLES   :: 4096 // style ids per attach; a full table starts a new epoch (D5)
MAX_INFLIGHT :: 1    // the core holds frames back once more than this many are unacknowledged
HISTORY_FRAME_BYTES :: 32 << 10 // history rows one frame carries, after the live rows (D8: low priority)

Sent_Key :: struct {
	grid: Grid_Id,
	line: Line,
}

// Placed: a placement the client holds. A virtual one (resolved from Unicode
// placeholders on the screen) stays while its line is in history, where no
// scan looks.
Placed :: struct {
	image:   u32,
	line:    Line,
	virtual: bool,
}

// Pixel_Src: where the pixels of a hash the client may ask for are (the
// frame of an image as it was at version).
Pixel_Src :: struct {
	image:   u32,
	frame:   int, // -1 = a still image's pixels
	version: u64,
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
	// History the client does not hold yet goes out below top_line, newest
	// first: a backfill up to budget.min after every new epoch, and the range
	// the client asked for (want_from ..< want_to).
	backfill_next:  Line,
	backfill_bytes: u64,
	backfill_done:  bool,
	want_from, want_to: Line,
	// owed: history lines the client never got (output scrolled past between
	// two frames) or holds stale (changed after it was sent), oldest first.
	owed:       [dynamic]Line,
	top:        Line, // top_line of the last frame
	title_buf:  [256]u8, // the title the client was last sent
	title_len:  int,
	sent:       map[Sent_Key]u64, // line → gen the client holds
	styles:     map[Style]u16,    // style → id defined for this client
	links:      map[u16]bool,     // core OSC 8 ids this client has a Link_Define for
	grids:      map[Grid_Id]u64,  // surface → fingerprint of the Grid_Desc the client holds
	images:     map[u32]u64,      // image → version of the define the client holds
	places:     map[u32]Placed,   // placements the client holds (ids are their fingerprints)
	pixel_src:  map[u64]Pixel_Src, // pixel hash → the frame of a define sent this epoch
	allocator:  mem.Allocator,
}

sync_init :: proc(s: ^Attach_Sync, caps: Caps, budget: History_Budget, allocator := context.allocator) -> Error {
	s^ = {caps = caps, budget = budget, full = true, allocator = allocator}
	s.sent = make(map[Sent_Key]u64, allocator)
	s.styles = make(map[Style]u16, allocator)
	s.links = make(map[u16]bool, allocator)
	s.grids = make(map[Grid_Id]u64, allocator)
	s.images = make(map[u32]u64, allocator)
	s.places = make(map[u32]Placed, allocator)
	s.pixel_src = make(map[u64]Pixel_Src, allocator)
	s.owed = make([dynamic]Line, allocator)
	return .None
}

sync_destroy :: proc(s: ^Attach_Sync) {
	delete(s.sent)
	delete(s.styles)
	delete(s.links)
	delete(s.grids)
	delete(s.images)
	delete(s.places)
	delete(s.pixel_src)
	delete(s.owed)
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

// sync_lost: the frames sent so far went with a dropped backlog. The client
// never gets them, so never acknowledges them: none is in flight any more,
// and the next frame starts a new epoch.
sync_lost :: proc(s: ^Attach_Sync) -> Error {
	s.acked = s.last_seq
	return sync_new_epoch(s)
}

// sync_request_history: the client asked for lines [from, to); the next
// frames carry them (the latest request replaces an unfinished one).
sync_request_history :: proc(s: ^Attach_Sync, from, to: Line) -> Error {
	if to <= from do return .Bad_Range
	s.want_from, s.want_to = from, to
	return .None
}

// sync_history_due: history is owed, so a frame is due even when the screen
// did not change.
sync_history_due :: proc(s: ^Attach_Sync) -> bool {
	return !s.backfill_done || s.want_to > s.want_from || len(s.owed) > 0
}

// sync_forget clears the per-epoch tables when a new epoch starts.
sync_forget :: proc(s: ^Attach_Sync) {
	clear(&s.sent)
	clear(&s.styles)
	clear(&s.links)
	clear(&s.grids)
	clear(&s.images)
	clear(&s.places)
	clear(&s.pixel_src)
	clear(&s.owed)
}
