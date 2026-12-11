package feature_history

import "base:runtime"
import proto "../../../packages/session_wire"
DEFAULT_MAX_BYTES :: 32 * 1024 * 1024 // 32 MiB
DEFAULT_MAX_BLOCK_BYTES :: 4 * 1024 * 1024 // 4 MiB
DEFAULT_MAX_BLOCKS_PER_SESSION :: 500

History_Opts :: struct {
	max_total_bytes:        int,
	max_block_bytes:        int,
	max_blocks_per_session: int,
}

Block_Meta :: struct {
	id:            u32,
	source:        proto.Block_Source,
	command:       string,
	has_exit_code: bool,
	exit_code:     i32,
	status:        proto.Finish_Status,
	cwd:           string,
	started_ns:    i64,
	ended_ns:      i64,
	num_lines:     int,
	gap:           bool,
	alt:           bool,
	truncated:     bool,
}

History_Block :: struct {
	session_id:    u32,
	id:            u32,
	source:        proto.Block_Source,
	command:       string,
	has_exit_code: bool,
	exit_code:     i32,
	status:        proto.Finish_Status,
	cwd:           string,
	started_ns:    i64,
	ended_ns:      i64,
	alt:           bool,
	gap:           bool,
	truncated:     bool,
	lines:         []string, // point into text
	text:          []u8,
	byte_size:     int,
}

Open_Block :: struct {
	id:            u32,
	source:        proto.Block_Source,
	command:       string,
	has_exit_code: bool,
	exit_code:     i32,
	status:        proto.Finish_Status,
	cwd:           string,
	started_ns:    i64,
	ended_ns:      i64,
	alt:           bool,
	gap:           bool,
	truncated:     bool,
	cont_tail:     bool,
	// The lines live in one buffer, not one allocation each: committed line k
	// is text[_open_line_start(k):ends[k]] for k in [first, len(ends)); lines
	// before first were trimmed and their bytes go at the next compaction.
	// The line not committed yet is text[ends[len(ends)-1]:] (all of text
	// when nothing is committed).
	text:          [dynamic]u8,
	ends:          [dynamic]int,
	first:         int,
	open_bytes:    int,
}

History_Node :: struct {
	block:      History_Block,
	prev_order: ^History_Node,
	next_order: ^History_Node,
	prev_sess:  ^History_Node,
	next_sess:  ^History_Node,
}

Session_History :: struct {
	id:             u32,
	blocks_head:    ^History_Node,
	blocks_tail:    ^History_Node,
	block_count:    int,
	last_block_id:  u32,
	has_open_block: bool,
	open:           Open_Block,
}

History_Store :: struct {
	opts:                 History_Opts,
	allocator:            runtime.Allocator,
	sessions:             map[u32]^Session_History,
	head_order:           ^History_Node,
	tail_order:           ^History_Node,
	total_bytes:          int,
	dropped_bytes_cap:    int,
	dropped_session_cap:  int,
	dropped_open_lines:   int,
	ignored_duplicate_id: int,
}
