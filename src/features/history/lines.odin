package feature_history

import "core:strings"
import proto "../../../packages/session_wire"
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
	o.text = make([dynamic]u8, store.allocator)
	o.ends = make([dynamic]int, store.allocator)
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
		if !(is_first && ev.cont_head) && _open_curr_len(o) > 0 {
			_commit_curr_line(store, o)
		}
		append(&o.text, ..transmute([]u8)line)
		o.open_bytes += len(line)
		store.total_bytes += len(line)
		if !is_last || !ev.cont_tail {
			_commit_curr_line(store, o)
		}
	}
	_enforce_open_block_bounds(store, sh)
}

// _commit_curr_line ends the line being built: its bytes are already in text.
// The budget counts each line as its bytes plus a string header, as the
// History_Block it becomes holds it.
@(private)
_commit_curr_line :: proc(store: ^History_Store, o: ^Open_Block) {
	append(&o.ends, len(o.text))
	added := size_of(string)
	o.open_bytes += added
	store.total_bytes += added
}

// _open_line_start: where committed line k (an index into ends) starts in text.
@(private)
_open_line_start :: proc(o: ^Open_Block, k: int) -> int {
	return 0 if k == 0 else o.ends[k - 1]
}

// _open_line_count: committed lines not trimmed.
@(private)
_open_line_count :: proc(o: ^Open_Block) -> int {
	return len(o.ends) - o.first
}

// _open_curr_len: bytes of the line not committed yet.
@(private)
_open_curr_len :: proc(o: ^Open_Block) -> int {
	return len(o.text) - _open_line_start(o, len(o.ends))
}
