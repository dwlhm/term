package feature_session_proto

// Live command blocks: stitched by core per command (133 C or pgrp child to finish)
// and announced as MSG_BLOCK notices (Complete, Partial, Clear, or Gap).
// Core does not store finished blocks (that is history layer 3, W3-4b).

MSG_BLOCK     :: u8(120)
MSG_BLOCK_SUB :: u8(78) // Block_Sub_Request -> MSG_OK | MSG_FAIL

Block_Kind :: enum u8 {
	Complete = 1,
	Partial  = 2,
	Clear    = 3,
	Gap      = 4,
}

Block_Source :: enum u8 {
	None         = 0,
	Osc133       = 1,
	Pgrp         = 2,
	Unstructured = 3,
}

Block_Event :: struct {
	session_id:    u32,
	block_id:      u32,
	kind:          Block_Kind,
	source:        Block_Source,
	command:       string,
	has_exit_code: bool,
	exit_code:     i32,
	status:        Finish_Status,
	cwd:           string,
	started_ns:    i64,
	ended_ns:      i64,
	alt:           bool,
	cont_head:     bool, // the first line continues the previous event's open last line
	cont_tail:     bool, // the last line is open: the next event's first line continues it
	lines:         []string,
}

Block_Sub_Request :: struct {
	id:     u32,
	enable: bool,
}
