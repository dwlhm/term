package feature_history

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

history_list :: proc(store: ^History_Store, session_id: u32, allocator := context.temp_allocator) -> []Block_Meta {
	if store == nil do return nil
	sh, ok := store.sessions[session_id]
	if !ok || sh.block_count == 0 do return nil
	result := make([]Block_Meta, sh.block_count, allocator)
	curr := sh.blocks_head
	idx := 0
	for curr != nil && idx < len(result) {
		b := &curr.block
		result[idx] = Block_Meta{
			id            = b.id,
			source        = b.source,
			command       = b.command,
			has_exit_code = b.has_exit_code,
			exit_code     = b.exit_code,
			status        = b.status,
			cwd           = b.cwd,
			started_ns    = b.started_ns,
			ended_ns      = b.ended_ns,
			num_lines     = len(b.lines),
			gap           = b.gap,
			alt           = b.alt,
			truncated     = b.truncated,
		}
		curr = curr.next_sess
		idx += 1
	}
	return result
}
