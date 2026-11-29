package feature_history

import "base:runtime"

@(private)
_link_node :: proc(store: ^History_Store, sh: ^Session_History, node: ^History_Node) {
	if sh.blocks_tail != nil {
		sh.blocks_tail.next_sess = node
		node.prev_sess = sh.blocks_tail
		sh.blocks_tail = node
	} else {
		sh.blocks_head = node
		sh.blocks_tail = node
	}
	sh.block_count += 1

	if store.tail_order != nil {
		store.tail_order.next_order = node
		node.prev_order = store.tail_order
		store.tail_order = node
	} else {
		store.head_order = node
		store.tail_order = node
	}
}

@(private)
_enforce_session_limit :: proc(store: ^History_Store, sh: ^Session_History) {
	for sh.block_count > store.opts.max_blocks_per_session && sh.blocks_head != nil {
		oldest := sh.blocks_head
		_unlink_node_sess(sh, oldest)
		_unlink_node_order(store, oldest)
		store.total_bytes -= oldest.block.byte_size
		store.dropped_session_cap += 1
		_destroy_history_block(&oldest.block, store.allocator)
		free(oldest, store.allocator)
	}
}

@(private)
_enforce_total_bytes_limit :: proc(store: ^History_Store) {
	for store.total_bytes > store.opts.max_total_bytes && store.head_order != nil {
		oldest := store.head_order
		sh, ok := store.sessions[oldest.block.session_id]
		if ok && sh != nil {
			_unlink_node_sess(sh, oldest)
		}
		_unlink_node_order(store, oldest)
		store.total_bytes -= oldest.block.byte_size
		store.dropped_bytes_cap += 1
		_destroy_history_block(&oldest.block, store.allocator)
		free(oldest, store.allocator)
	}
}
