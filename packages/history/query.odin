package history

history_last :: proc(store: ^History_Store, session_id: u32) -> (^History_Block, bool) {
	if store == nil do return nil, false
	sh, ok := store.sessions[session_id]
	if !ok || sh.blocks_tail == nil do return nil, false
	return &sh.blocks_tail.block, true
}

history_nth :: proc(store: ^History_Store, session_id: u32, n_from_back: int) -> (^History_Block, bool) {
	if store == nil || n_from_back <= 0 do return nil, false
	sh, ok := store.sessions[session_id]
	if !ok || sh.blocks_tail == nil do return nil, false
	curr := sh.blocks_tail
	idx := 1
	for curr != nil {
		if idx == n_from_back {
			return &curr.block, true
		}
		curr = curr.prev_sess
		idx += 1
	}
	return nil, false
}

history_by_id :: proc(store: ^History_Store, session_id: u32, block_id: u32) -> (^History_Block, bool) {
	if store == nil || block_id == 0 do return nil, false
	sh, ok := store.sessions[session_id]
	if !ok do return nil, false
	curr := sh.blocks_tail
	for curr != nil {
		if curr.block.id == block_id {
			return &curr.block, true
		}
		curr = curr.prev_sess
	}
	return nil, false
}

// history_list fills out with the session's blocks, oldest first, and returns
// how many it wrote (at most len(out)); it allocates nothing. The strings
// are the store's: valid until the next ingest.
history_list :: proc(store: ^History_Store, session_id: u32, out: []Block_Meta) -> int {
	if store == nil do return 0
	sh, ok := store.sessions[session_id]
	if !ok do return 0
	curr := sh.blocks_head
	idx := 0
	for curr != nil && idx < len(out) {
		out[idx] = history_block_meta(&curr.block)
		curr = curr.next_sess
		idx += 1
	}
	return idx
}

// history_block_meta: what a listing shows of block b.
history_block_meta :: proc(b: ^History_Block) -> Block_Meta {
	return {
		id         = b.id,
		source     = b.source,
		command    = b.command,
		exit_code  = b.exit_code,
		status     = b.status,
		cwd        = b.cwd,
		started_ns = b.started_ns,
		ended_ns   = b.ended_ns,
		num_lines  = len(b.lines),
		gap        = b.gap,
		alt        = b.alt,
		truncated  = b.truncated,
	}
}
