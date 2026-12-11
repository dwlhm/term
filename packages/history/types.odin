package history

// The store of finished command blocks (OSC 133: command, cwd, exit code,
// times, output lines) per session, in a fixed byte budget, and the queries
// on it. Pure memory: no socket, no clock, no wire types. The history tier
// turns the core's BLOCK notices into Events.

import "base:runtime"

DEFAULT_MAX_BYTES :: 32 * 1024 * 1024 // 32 MiB
DEFAULT_MAX_BLOCK_BYTES :: 4 * 1024 * 1024 // 4 MiB
DEFAULT_MAX_BLOCKS_PER_SESSION :: 500

// Source: how the block's boundaries were found.
Source :: enum u8 {
	None,
	Osc133,
	Pgrp,
	Unstructured,
}

// Status: how the command finished, as its shell reported it.
Status :: enum u8 {
	None,
	Ok,
	Error,
}

// Block_Update: what an event says of one block. lines are its output in
// this event: cont_head says the first continues the last open line,
// cont_tail that the last stays open.
Block_Update :: struct {
	block_id:   u32,
	source:     Source,
	command:    string,
	exit_code:  Maybe(i32),
	status:     Status,
	cwd:        string,
	started_ns: i64,
	ended_ns:   i64,
	alt:        bool,
	cont_head:  bool,
	cont_tail:  bool,
	lines:      []string,
}

Partial  :: distinct Block_Update // more of an open block
Complete :: distinct Block_Update // the block's last event: it closes
Gap      :: struct {}             // events were lost: the open block closes as gap
Clear    :: struct {}             // the session's history is cleared

Event :: union {
	Partial,
	Complete,
	Gap,
	Clear,
}

// BLOCK_OVERHEAD_BYTES: what holding one block costs besides its text; an
// open block counts it from the start, so it closes at the size it had open.
BLOCK_OVERHEAD_BYTES :: size_of(History_Node) + size_of(History_Block)

// LINE_HEADER_BYTES: what a committed line costs besides its bytes (the
// string that points at them in its block).
LINE_HEADER_BYTES :: size_of(string)

History_Opts :: struct {
	max_total_bytes:        int,
	max_block_bytes:        int,
	max_blocks_per_session: int,
}

Block_Meta :: struct {
	id:            u32,
	source:        Source,
	command:       string,
	exit_code:     Maybe(i32), // nil: the block reported none
	status:        Status,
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
	source:        Source,
	command:       string,
	exit_code:     Maybe(i32), // nil: the block reported none
	status:        Status,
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
	source:        Source,
	command:       string,
	exit_code:     Maybe(i32), // nil: the block reported none
	status:        Status,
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
