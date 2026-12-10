package feature_control

// Term Control Protocol (text line protocol for app path)
// Feature Composition Layer (src/features/control/*). Pure: no I/O, no app state.

import "core:fmt"
import "core:strings"

Split_Dir :: enum u8 {
	Horizontal,
	Vertical,
}

Control_Verb :: enum u8 {
	Ping,
	View_Ls,
	Group_New,
	Group_Ls,
	Group_Rename,
	Group_Close,
	Tab_New,
	Tab_Close,
	Tab_Rename,
	Tab_Move,
	Pane_Split,
	Pane_Close,
	Pane_Swap,
}

Control_Request :: struct {
	verb:        Control_Verb,
	view_id:     u32,
	group_id:    u32,
	group_name:  string,
	tab_id:      u32,
	pane_id:     u32,
	session_id:  u32,
	target_pane: u32,
	split_dir:   Split_Dir,
	ratio:       f32,
	name:        string,
	index:       int,
	auto_rename: bool,
	tree:        bool,
	ungroup:     bool,
	json:        bool,
}

Control_Parse_Error :: enum u8 {
	None,
	Empty,
	Unknown_Verb,
	Missing_Id,
	Bad_Id,
	Missing_Arg,
	Bad_Arg,
	Missing_Direction,
	Bad_Direction,
	Extra_Args,
}

Control_Err_Code :: enum u8 {
	Bad_Request,
	Not_Found,
	Exited,
	Internal,
	GUI_Unavailable,
	Timeout,
}

@(private = "file")
_ERR_CODES := [Control_Err_Code]string{
	.Bad_Request     = "bad_request",
	.Not_Found       = "not_found",
	.Exited          = "exited",
	.Internal        = "internal",
	.GUI_Unavailable = "gui_unavailable",
	.Timeout         = "timeout",
}

@(private = "file")
_PARSE_MESSAGES := [Control_Parse_Error]string{
	.None              = "",
	.Empty             = "empty request",
	.Unknown_Verb      = "unknown command",
	.Missing_Id        = "missing id",
	.Bad_Id            = "invalid id",
	.Missing_Arg       = "missing argument",
	.Bad_Arg           = "invalid argument",
	.Missing_Direction = "missing split direction (h|v)",
	.Bad_Direction     = "invalid split direction (expected h|v|right|down)",
	.Extra_Args        = "too many arguments",
}

control_write_ok :: proc(b: ^strings.Builder) { fmt.sbprintf(b, "ok\n") }

control_write_err :: proc(b: ^strings.Builder, code: Control_Err_Code, message: string) {
	fmt.sbprintf(b, "err %s", _ERR_CODES[code])
	if len(message) > 0 {
		strings.write_byte(b, ' ')
		_write_sanitized(b, message)
	}
	strings.write_byte(b, '\n')
}

// control_err_code_parse reads the code word of an "err <code>" reply.
control_err_code_parse :: proc(word: string) -> (code: Control_Err_Code, ok: bool) {
	for name, c in _ERR_CODES do if name == word do return c, true
	return {}, false
}

control_parse_error_message :: proc(err: Control_Parse_Error) -> string {
	return _PARSE_MESSAGES[err]
}

control_split_reply :: proc(reply: string) -> (ok: bool, code, message, body: string, well_formed: bool) {
	nl := strings.index_byte(reply, '\n')
	if nl < 0 do return false, "", "", "", false
	head := reply[:nl]
	body = reply[nl + 1:]
	if head == "ok" do return true, "", "", body, true
	if !strings.has_prefix(head, "err ") do return false, "", "", body, false
	rest := head[4:]
	sep := strings.index_byte(rest, ' ')
	if sep < 0 do return false, rest, "", body, true
	return false, rest[:sep], rest[sep + 1:], body, true
}

@(private = "file")
_write_sanitized :: proc(b: ^strings.Builder, s: string) {
	start := 0
	for i in 0..<len(s) {
		c := s[i]
		if c != '\t' && c != '\n' && c != '\r' do continue
		if i > start do strings.write_string(b, s[start:i])
		strings.write_byte(b, ' ')
		start = i + 1
	}
	if start < len(s) do strings.write_string(b, s[start:])
}
