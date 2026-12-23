package feature_program

// App path window layout operations for program p.
// Part of Tier 2 Derived Services (src/features/program/*).

import "core:c"
import "core:fmt"
import ctrl_feat "../control"
import rt "../session_runtime"
import ipc "../../../packages/ipc"
import lua "../../platform/lua"

op_tab_new :: proc(pg: ^Program, L: ^lua.State) -> (c.int, string) {
	sid, _ := _opt_u32(L, 2, "session")
	vid, _ := _opt_u32(L, 2, "view")
	return 0, _window_send({verb = .Tab_New, view_id = vid, session_id = sid})
}

// op_pane_split splits the focused session's pane, showing session (or a new
// shell) beside it.
op_pane_split :: proc(pg: ^Program, L: ^lua.State) -> (c.int, string) {
	if _, has_tab := _opt_u32(L, 2, "tab"); has_tab do return 0, "pane split: tab is no option; it splits the focused session"
	sid, _ := _opt_u32(L, 2, "session")
	lua.getfield(L, 2, "dir")
	dir := lua.tostring(L, -1) if lua.type(L, -1) == .String else ""
	lua.pop(L, 1)
	if len(dir) == 0 {
		lua.getfield(L, 2, "direction")
		dir = lua.tostring(L, -1) if lua.type(L, -1) == .String else "h"
		lua.pop(L, 1)
	}
	req := ctrl_feat.Control_Request{verb = .Session_Split, other_id = sid}
	switch dir {
	case "h", "horizontal", "right": req.split_dir = .Horizontal
	case "v", "vertical", "down":     req.split_dir = .Vertical
	case: return 0, fmt.tprintf("pane split: invalid direction %q", dir)
	}
	return 0, _window_send(req)
}

op_window :: proc(pg: ^Program, L: ^lua.State) -> (c.int, string) {
	lua.rawgeti(L, 2, 1)
	verb := lua.tostring(L, -1)
	lua.pop(L, 1)
	sid, has_sid := _window_session(L)
	req: ctrl_feat.Control_Request
	switch verb {
	case "split":
		lua.getfield(L, 2, "direction")
		dir := lua.tostring(L, -1) if lua.type(L, -1) == .String else "h"
		lua.pop(L, 1)
		req = {verb = .Session_Split, other_id = sid}
		switch dir {
		case "right", "horizontal", "h", "left": req.split_dir = .Horizontal
		case "down", "vertical", "v", "up":      req.split_dir = .Vertical
		case: return 0, fmt.tprintf("window split: direction %q is not right, down, left or up", dir)
		}
	case "tab":    req = {verb = .Tab_New, session_id = sid}
	case "show":   req = {verb = .Ping}
	case "attach":
		if !has_sid do return 0, "window attach needs a session"
		req = {verb = .Session_Attach, session_id = sid}
	case: return 0, fmt.tprintf("window: %q is not split, tab, show or attach", verb)
	}
	return 0, _window_send(req)
}

@(private = "file")
_opt_u32 :: proc(L: ^lua.State, idx: c.int, field: cstring) -> (u32, bool) {
	lua.getfield(L, idx, field)
	defer lua.pop(L, 1)
	if lua.type(L, -1) != .Number do return 0, false
	v := lua.tointegerx(L, -1, nil)
	if v <= 0 || v > 0xFFFF_FFFF do return 0, false
	return u32(v), true
}

@(private = "file")
_window_session :: proc(L: ^lua.State) -> (u32, bool) {
	return _opt_u32(L, 2, "session")
}

@(private = "file")
_window_send :: proc(req: ctrl_feat.Control_Request) -> string {
	cmd := ctrl_feat.control_format_request(req)
	at_buf: [256]u8
	at, aerr := rt.control_endpoint(at_buf[:])
	if aerr.kind != .None do return "window: the GUI is not available"
	reply_buf: [rt.CONTROL_MAX_REPLY]u8
	reply, err := ctrl_feat.control_request(at, cmd, reply_buf[:])
	if err.kind == .No_Server do return "window: the GUI is not running"
	if err.kind != .None do return fmt.tprintf("window: %s", err.reason if len(err.reason) > 0 else ipc.error_message(err))
	ok, code, msg, _, well_formed := ctrl_feat.control_split_reply(reply)
	if well_formed && ok do return ""
	if len(msg) > 0 do return fmt.tprintf("window: %s", msg)
	if len(code) > 0 do return fmt.tprintf("window: %s", code)
	return "window: the GUI gave a malformed reply"
}
