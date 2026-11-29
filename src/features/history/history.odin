package feature_history

import "base:runtime"
import "core:strings"
import proto "../session_proto"

history_init :: proc(store: ^History_Store, opts := History_Opts{}, allocator := context.allocator) {
	store^ = {}
	store.allocator = allocator
	max_total := opts.max_total_bytes if opts.max_total_bytes > 0 else DEFAULT_MAX_BYTES
	max_block := opts.max_block_bytes if opts.max_block_bytes > 0 else DEFAULT_MAX_BLOCK_BYTES
	if max_block > max_total {
		max_block = max_total
	}
	store.opts.max_total_bytes = max_total
	store.opts.max_block_bytes = max_block
	store.opts.max_blocks_per_session = opts.max_blocks_per_session if opts.max_blocks_per_session > 0 else DEFAULT_MAX_BLOCKS_PER_SESSION
	store.sessions = make(map[u32]^Session_History, 16, allocator)
}

history_destroy :: proc(store: ^History_Store) {
	if store == nil do return
	node := store.head_order
	for node != nil {
		next := node.next_order
		_destroy_history_block(&node.block, store.allocator)
		free(node, store.allocator)
		node = next
	}
	for _, sh in store.sessions {
		if sh.has_open_block {
			_destroy_open_block(&sh.open, store.allocator)
		}
		free(sh, store.allocator)
	}
	delete(store.sessions)
	store^ = {}
}

history_forget :: proc(store: ^History_Store, session_id: u32) {
	if store == nil do return
	sh, ok := store.sessions[session_id]
	if !ok do return
	node := sh.blocks_head
	for node != nil {
		next := node.next_sess
		_unlink_node_order(store, node)
		store.total_bytes -= node.block.byte_size
		_destroy_history_block(&node.block, store.allocator)
		free(node, store.allocator)
		node = next
	}
	if sh.has_open_block {
		store.total_bytes -= sh.open.open_bytes
		_destroy_open_block(&sh.open, store.allocator)
	}
	delete_key(&store.sessions, session_id)
	free(sh, store.allocator)
}

@(private)
_unlink_node_order :: proc(store: ^History_Store, node: ^History_Node) {
	if node.prev_order != nil {
		node.prev_order.next_order = node.next_order
	} else {
		store.head_order = node.next_order
	}
	if node.next_order != nil {
		node.next_order.prev_order = node.prev_order
	} else {
		store.tail_order = node.prev_order
	}
	node.prev_order = nil
	node.next_order = nil
}

@(private)
_unlink_node_sess :: proc(sh: ^Session_History, node: ^History_Node) {
	if node.prev_sess != nil {
		node.prev_sess.next_sess = node.next_sess
	} else {
		sh.blocks_head = node.next_sess
	}
	if node.next_sess != nil {
		node.next_sess.prev_sess = node.prev_sess
	} else {
		sh.blocks_tail = node.prev_sess
	}
	node.prev_sess = nil
	node.next_sess = nil
	sh.block_count -= 1
}

@(private)
_destroy_history_block :: proc(b: ^History_Block, allocator: runtime.Allocator) {
	delete(b.command, allocator)
	delete(b.cwd, allocator)
	for line in b.lines {
		delete(line, allocator)
	}
	delete(b.lines, allocator)
	b^ = {}
}

@(private)
_destroy_open_block :: proc(o: ^Open_Block, allocator: runtime.Allocator) {
	delete(o.command, allocator)
	delete(o.cwd, allocator)
	for line in o.lines {
		delete(line, allocator)
	}
	delete(o.lines)
	delete(o.curr_line)
	o^ = {}
}
