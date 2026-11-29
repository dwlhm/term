package feature_history

import "base:runtime"
import "core:strings"
import proto "../session_proto"

@(private)
_init_open_block :: proc(sh: ^Session_History, ev: proto.Block_Event, allocator: runtime.Allocator) {
	sh.has_open_block = true
	o := &sh.open
	o^ = {}
	o.id = ev.block_id
	o.source = ev.source
	o.command = strings.clone(ev.command, allocator)
	o.has_exit_code = ev.has_exit_code
	o.exit_code = ev.exit_code
	o.status = ev.status
	o.cwd = strings.clone(ev.cwd, allocator)
	o.started_ns = ev.started_ns
	o.ended_ns = ev.ended_ns
	o.alt = ev.alt
	o.cont_tail = ev.cont_tail
	o.lines = make([dynamic]string, allocator)
	o.curr_line = make([dynamic]u8, allocator)
}

@(private)
_update_open_meta :: proc(o: ^Open_Block, ev: proto.Block_Event, allocator: runtime.Allocator) {
	if len(o.command) == 0 && len(ev.command) > 0 {
		delete(o.command, allocator)
		o.command = strings.clone(ev.command, allocator)
	}
	if len(o.cwd) == 0 && len(ev.cwd) > 0 {
		delete(o.cwd, allocator)
		o.cwd = strings.clone(ev.cwd, allocator)
	}
	o.has_exit_code = ev.has_exit_code
	o.exit_code = ev.exit_code
	o.status = ev.status
	o.ended_ns = ev.ended_ns
	o.alt = ev.alt
	if o.source == .None do o.source = ev.source
}

@(private)
_append_event_lines :: proc(o: ^Open_Block, ev: proto.Block_Event, allocator: runtime.Allocator) {
	if o.alt || len(ev.lines) == 0 do return
	for line, i in ev.lines {
		is_first := i == 0
		is_last := i == len(ev.lines) - 1
		if is_first && ev.cont_head {
			append(&o.curr_line, ..transmute([]u8)line)
		} else {
			if len(o.curr_line) > 0 {
				_commit_curr_line(o, allocator)
			}
			append(&o.curr_line, ..transmute([]u8)line)
		}
		if is_last && ev.cont_tail {
			// keep curr_line open for next event
		} else {
			_commit_curr_line(o, allocator)
		}
	}
}

@(private)
_commit_curr_line :: proc(o: ^Open_Block, allocator: runtime.Allocator) {
	s := strings.clone(string(o.curr_line[:]), allocator)
	append(&o.lines, s)
	clear(&o.curr_line)
}

@(private)
_close_open_block :: proc(store: ^History_Store, sh: ^Session_History) {
	if !sh.has_open_block do return
	o := &sh.open
	if len(o.curr_line) > 0 {
		_commit_curr_line(o, store.allocator)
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
		lines         = o.lines[:],
	}
	delete(o.curr_line)
	b.byte_size = _compute_block_bytes(b)
	sh.has_open_block = false
	if b.id > sh.last_block_id {
		sh.last_block_id = b.id
	}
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
