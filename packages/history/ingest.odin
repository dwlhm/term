package history

// history_ingest applies one event of session's blocks; any order of events
// keeps the budget.
history_ingest :: proc(store: ^History_Store, session_id: u32, ev: Event) {
	if store == nil do return
	sh := _get_or_create_session(store, session_id)
	switch e in ev {
	case Clear:    _handle_clear(store, sh)
	case Gap:      _handle_gap(store, sh)
	case Partial:  _handle_partial(store, sh, Block_Update(e))
	case Complete: _handle_complete(store, sh, Block_Update(e))
	}
}

@(private)
_get_or_create_session :: proc(store: ^History_Store, session_id: u32) -> ^Session_History {
	sh, ok := store.sessions[session_id]
	if ok do return sh
	sh = new(Session_History, store.allocator)
	sh^ = {}
	sh.id = session_id
	store.sessions[session_id] = sh
	return sh
}

@(private)
_handle_clear :: proc(store: ^History_Store, sh: ^Session_History) {
	node := sh.blocks_head
	for node != nil {
		next := node.next_sess
		_unlink_node_order(store, node)
		store.total_bytes -= node.block.byte_size
		_destroy_history_block(&node.block, store.allocator)
		free(node, store.allocator)
		node = next
	}
	sh.blocks_head = nil
	sh.blocks_tail = nil
	sh.block_count = 0
	if sh.has_open_block {
		store.total_bytes -= sh.open.open_bytes
		_destroy_open_block(&sh.open, store.allocator)
		sh.has_open_block = false
	}
}

@(private)
_handle_gap :: proc(store: ^History_Store, sh: ^Session_History) {
	if !sh.has_open_block do return
	sh.open.gap = true
	_close_open_block(store, sh)
}

@(private)
_handle_partial :: proc(store: ^History_Store, sh: ^Session_History, ev: Block_Update) {
	if ev.block_id != 0 && ev.block_id <= sh.last_block_id {
		store.ignored_duplicate_id += 1
		return
	}
	if !sh.has_open_block {
		_init_open_block(store, sh, ev)
	} else if sh.open.id != ev.block_id {
		_close_open_block(store, sh)
		_init_open_block(store, sh, ev)
	}
	_append_event_lines(store, sh, ev)
	sh.open.cont_tail = ev.cont_tail
}

@(private)
_handle_complete :: proc(store: ^History_Store, sh: ^Session_History, ev: Block_Update) {
	if ev.block_id != 0 && ev.block_id <= sh.last_block_id {
		store.ignored_duplicate_id += 1
		return
	}
	if !sh.has_open_block {
		_init_open_block(store, sh, ev)
	} else if sh.open.id != ev.block_id {
		_close_open_block(store, sh)
		_init_open_block(store, sh, ev)
	}
	_update_open_meta(store, &sh.open, ev)
	_append_event_lines(store, sh, ev)
	sh.open.cont_tail = false
	_close_open_block(store, sh)
}
