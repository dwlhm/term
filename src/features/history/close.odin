package feature_history

@(private)
_trim_open_lines_batch :: proc(store: ^History_Store, o: ^Open_Block, target_bytes: int) {
	if o.open_bytes <= target_bytes || len(o.lines) == 0 do return
	k := 0
	freed := 0
	for line in o.lines {
		freed += len(line) + size_of(string)
		k += 1
		if o.open_bytes - freed <= target_bytes do break
	}
	for i in 0..<k {
		delete(o.lines[i], store.allocator)
	}
	remove_range(&o.lines, 0, k)
	o.open_bytes -= freed
	store.total_bytes -= freed
	o.truncated = true
	store.dropped_open_lines += k
}

@(private)
_enforce_open_block_bounds :: proc(store: ^History_Store, sh: ^Session_History) {
	o := &sh.open
	if o.open_bytes > store.opts.max_block_bytes {
		_trim_open_lines_batch(store, o, store.opts.max_block_bytes)
	}
	_enforce_total_bytes_limit(store)
}

@(private)
_close_open_block :: proc(store: ^History_Store, sh: ^Session_History) {
	if !sh.has_open_block do return
	o := &sh.open
	if len(o.curr_line) > 0 {
		_commit_curr_line(store, o)
		_enforce_open_block_bounds(store, sh)
	}
	b := History_Block{
		session_id    = sh.id,
		id            = o.id,
		source        = o.source,
		command       = o.command,
		has_exit_code = o.has_exit_code,
		exit_code     = o.exit_code,
		status        = o.status,
		cwd           = o.cwd,
		started_ns    = o.started_ns,
		ended_ns      = o.ended_ns,
		alt           = o.alt,
		gap           = o.gap,
		truncated     = o.truncated,
		lines         = o.lines[:],
	}
	delete(o.curr_line)
	b.byte_size = _compute_block_bytes(b)
	sh.has_open_block = false
	if b.id > sh.last_block_id {
		sh.last_block_id = b.id
	}
	store.total_bytes -= o.open_bytes
	_add_block_to_store(store, sh, b)
}

@(private)
_compute_block_bytes :: proc(b: History_Block) -> int {
	total := size_of(History_Node) + size_of(History_Block)
	total += len(b.command) + len(b.cwd)
	total += len(b.lines) * size_of(string)
	for line in b.lines {
		total += len(line)
	}
	return total
}

@(private)
_add_block_to_store :: proc(store: ^History_Store, sh: ^Session_History, b: History_Block) {
	node := new(History_Node, store.allocator)
	node^ = {}
	node.block = b
	_link_node(store, sh, node)
	store.total_bytes += b.byte_size
	_enforce_session_limit(store, sh)
	_enforce_total_bytes_limit(store)
}
