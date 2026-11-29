package feature_session_proto

// Messages for the history protocol (socket `history.sock`).
// Kinds start from low numbers; HELLO (10) and FAIL (84) match the shared kinds.

MSG_HISTORY_LIST        :: u8(30) // History_List_Req -> MSG_HISTORY_LIST_RESULT | MSG_FAIL
MSG_HISTORY_LIST_RESULT :: u8(31) // History_List_Result
MSG_HISTORY_READ        :: u8(32) // History_Read_Req -> MSG_HISTORY_BLOCK | MSG_FAIL
MSG_HISTORY_BLOCK       :: u8(33) // History_Block_Result

History_Sel :: enum u8 {
	Last = 0,
	Nth  = 1,
	Id   = 2,
}

History_Meta :: struct {
	id:            u32,
	source:        Block_Source,
	command:       string,
	has_exit_code: bool,
	exit_code:     i32,
	status:        Finish_Status,
	cwd:           string,
	started_ns:    i64,
	ended_ns:      i64,
	lines:         u32,
	gap:           bool,
	alt:           bool,
	truncated:     bool,
}

History_List_Req :: struct {
	session: u32,
}

History_List_Result :: struct {
	items: []History_Meta,
}

History_Read_Req :: struct {
	session:   u32,
	sel:       History_Sel,
	arg:       u32,
	from_line: u32,
	max_lines: u32,
}

History_Block_Result :: struct {
	meta:        History_Meta,
	total_lines: u32,
	from_line:   u32,
	lines:       []string,
}
