package feature_history

import "base:runtime"
import "core:strings"
import proto "../session_proto"

@(private)
_init_open_block :: proc(store: ^History_Store, sh: ^Session_History, ev: proto.Block_Event) {
	sh.has_open_block = true
	o := &sh.open
	o^ = {}
	o.id = ev.block_id
	o.source = ev.source
	o.command = strings.clone(ev.command, store.allocator)
	o.has_exit_code = ev.has_exit_code
	o.exit_code = ev.exit_code
	o.status = ev.status
	o.cwd = strings.clone(ev.cwd, store.allocator)
	o.started_ns = ev.started_ns
	o.ended_ns = ev.ended_ns
	o.alt = ev.alt
	o.cont_tail = ev.cont_tail
	o.lines = make([dynamic]string, store.allocator)
	o.curr_line = make([dynamic]u8, store.allocator)
	o.open_bytes = len(o.command) + len(o.cwd)
	store.total_bytes += o.open_bytes
	_enforce_total_bytes_limit(store)
}

@(private)
_update_open_meta :: proc(store: ^History_Store, o: ^Open_Block, ev: proto.Block_Event) {
	if len(o.command) == 0 && len(ev.command) > 0 {
		diff := len(ev.command)
		o.command = strings.clone(ev.command, store.allocator)
		o.open_bytes += diff
		store.total_bytes += diff
	}
	if len(o.cwd) == 0 && len(ev.cwd) > 0 {
		diff := len(ev.cwd)
		o.cwd = strings.clone(ev.cwd, store.allocator)
		o.open_bytes += diff
		store.total_bytes += diff
	}
	o.has_exit_code = ev.has_exit_code
	o.exit_code = ev.exit_code
	o.status = ev.status
	o.ended_ns = ev.ended_ns
	o.alt = ev.alt
	if o.source == .None do o.source = ev.source
	_enforce_total_bytes_limit(store)
}

@(private)
_append_event_lines :: proc(store: ^History_Store, sh: ^Session_History, ev: proto.Block_Event) {
	o := &sh.open
	if o.alt || len(ev.lines) == 0 do return
	for line, i in ev.lines {
		is_first := i == 0
		is_last := i == len(ev.lines) - 1
		if is_first && ev.cont_head {
			append(&o.curr_line, ..transmute([]u8)line)
			o.open_bytes += len(line)
			store.total_bytes += len(line)
		} else {
			if len(o.curr_line) > 0 {
				_commit_curr_line(store, o)
			}
			append(&o.curr_line, ..transmute([]u8)line)
			o.open_bytes += len(line)
			store.total_bytes += len(line)
		}
		if !is_last || !ev.cont_tail {
			_commit_curr_line(store, o)
		}
		_enforce_open_block_bounds(store, sh)
	}
}

@(private)
_commit_curr_line :: proc(store: ^History_Store, o: ^Open_Block) {
	s := strings.clone(string(o.curr_line[:]), store.allocator)
	append(&o.lines, s)
	clear(&o.curr_line)
	added := size_of(string)
	o.open_bytes += added
	store.total_bytes += added
}
