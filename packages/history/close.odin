package history

import "base:runtime"
import "core:unicode/utf8"

@(private)
_trim_open_lines_batch :: proc(store: ^History_Store, o: ^Open_Block, target_bytes: int) {
	if o.open_bytes <= target_bytes || _open_line_count(o) == 0 do return
	k := o.first
	freed := 0
	for k < len(o.ends) {
		freed += o.ends[k] - _open_line_start(o, k) + LINE_HEADER_BYTES
		k += 1
		if o.open_bytes - freed <= target_bytes do break
	}
	store.dropped_open_lines += k - o.first
	o.first = k
	o.open_bytes -= freed
	store.total_bytes -= freed
	o.truncated = true
	if o.first * 2 >= len(o.ends) do _compact_open_lines(o)
}

// _compact_open_lines drops the bytes and ends of trimmed lines. Trimming only
// moves first; compacting once half the lines are dead keeps a trim amortised
// O(1) per line and the buffer within twice the bytes it holds.
@(private)
_compact_open_lines :: proc(o: ^Open_Block) {
	if o.first == 0 do return
	shift := _open_line_start(o, o.first)
	live := len(o.ends) - o.first
	copy(o.text[:], o.text[shift:])
	resize(&o.text, len(o.text) - shift)
	for i in 0 ..< live do o.ends[i] = o.ends[o.first + i] - shift
	resize(&o.ends, live)
	o.first = 0
}

// _shrink_open_block brings o down to target bytes: its oldest committed lines
// go first; then, a line still open past the room left keeps its head and
// loses its tail (at a rune boundary), as does whatever later continues it.
// The block's own overhead, command and cwd are never cut.
@(private)
_shrink_open_block :: proc(store: ^History_Store, o: ^Open_Block, target_bytes: int) {
	_trim_open_lines_batch(store, o, target_bytes)
	excess := o.open_bytes - target_bytes
	curr := _open_curr_len(o)
	if excess <= 0 || curr == 0 do return
	start := _open_line_start(o, len(o.ends))
	keep := max(curr - excess, 0)
	for keep > 0 && !utf8.rune_start(o.text[start + keep]) do keep -= 1
	dropped := curr - keep
	resize(&o.text, start + keep)
	o.open_bytes -= dropped
	store.total_bytes -= dropped
	o.truncated = true
}

@(private)
_enforce_open_block_bounds :: proc(store: ^History_Store, sh: ^Session_History) {
	o := &sh.open
	if o.open_bytes > store.opts.max_block_bytes {
		_shrink_open_block(store, o, store.opts.max_block_bytes)
	}
	_enforce_total_bytes_limit(store)
}

@(private)
_close_open_block :: proc(store: ^History_Store, sh: ^Session_History) {
	if !sh.has_open_block do return
	o := &sh.open
	if _open_curr_len(o) > 0 {
		_commit_curr_line(store, o)
		_enforce_open_block_bounds(store, sh)
	}
	text, lines := _open_lines_take(o, store.allocator)
	b := History_Block{
		session_id    = sh.id,
		id            = o.id,
		source        = o.source,
		command       = o.command,
		exit_code     = o.exit_code,
		status        = o.status,
		cwd           = o.cwd,
		started_ns    = o.started_ns,
		ended_ns      = o.ended_ns,
		alt           = o.alt,
		gap           = o.gap,
		truncated     = o.truncated,
		lines         = lines,
		text          = text,
	}
	b.byte_size = _compute_block_bytes(b)
	sh.has_open_block = false
	if b.id > sh.last_block_id {
		sh.last_block_id = b.id
	}
	store.total_bytes -= o.open_bytes
	_add_block_to_store(store, sh, b)
}

// _open_lines_take moves o's committed lines into a closed block's storage
// (one byte buffer, one array of strings into it) and frees o's buffers.
@(private)
_open_lines_take :: proc(o: ^Open_Block, allocator: runtime.Allocator) -> (text: []u8, lines: []string) {
	n := _open_line_count(o)
	if n > 0 {
		from := _open_line_start(o, o.first)
		text = make([]u8, o.ends[len(o.ends) - 1] - from, allocator)
		copy(text, o.text[from:])
		lines = make([]string, n, allocator)
		for &line, i in lines {
			k := o.first + i
			line = string(text[_open_line_start(o, k) - from:o.ends[k] - from])
		}
	}
	delete(o.text)
	delete(o.ends)
	o.text, o.ends, o.first = nil, nil, 0
	return
}

@(private)
_compute_block_bytes :: proc(b: History_Block) -> int {
	total := BLOCK_OVERHEAD_BYTES
	total += len(b.command) + len(b.cwd)
	total += len(b.lines) * LINE_HEADER_BYTES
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
