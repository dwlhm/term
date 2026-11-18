package feature_program

// p:window{verb, …}: the GUI window Term shows sessions in, through its
// control socket — {"split", direction = right|down|left|up, session = id},
// {"tab", session = id}, {"show"}, {"attach", session = id}.

import "core:c"
import "core:fmt"
import "core:time"
import ctrl_feat "../control"
import proto "../session_proto"
import ipc "../../platform/ipc"
import lua "../../platform/lua"

WINDOW_BUSY_TRIES :: 5

op_window :: proc(pg: ^Program, L: ^lua.State) -> (c.int, string) {
	lua.rawgeti(L, 2, 1)
	verb := lua.tostring(L, -1)
	lua.pop(L, 1)
	sid, has_sid := _window_session(L)
	cmd: string
	switch verb {
	case "split":
		lua.getfield(L, 2, "direction")
		dir := lua.tostring(L, -1) if lua.type(L, -1) == .String else "right"
		lua.pop(L, 1)
		switch dir {
		case "right", "down", "left", "up":
		case: return 0, fmt.tprintf("window split: direction %q is not right, down, left or up", dir)
		}
		cmd = fmt.tprintf("split %s %d", dir, sid) if has_sid else fmt.tprintf("split %s", dir)
	case "tab":    cmd = fmt.tprintf("tab %d", sid) if has_sid else "tab"
	case "show":   cmd = "show"
	case "attach":
		if !has_sid do return 0, "window attach needs a session"
		cmd = fmt.tprintf("attach %d", sid)
	case: return 0, fmt.tprintf("window: %q is not split, tab, show or attach", verb)
	}
	return 0, _window_send(cmd)
}

@(private = "file")
_window_session :: proc(L: ^lua.State) -> (u32, bool) {
	lua.getfield(L, 2, "session")
	defer lua.pop(L, 1)
	if lua.type(L, -1) != .Number do return 0, false
	v := lua.tointegerx(L, -1, nil)
	if v <= 0 || v > 0xFFFF_FFFF do return 0, false
	return u32(v), true
}

// _window_send: "" when the window did it; it is retried while busy.
@(private = "file")
_window_send :: proc(cmd: string) -> string {
	at_buf: [256]u8
	at, aerr := proto.control_endpoint(at_buf[:])
	if aerr.kind != .None do return "window: the GUI is not available"
	reply_buf: [proto.CONTROL_MAX_REPLY]u8
	reply: string
	err: ipc.Error
	backoff := 25 * time.Millisecond
	for attempt in 0 ..< WINDOW_BUSY_TRIES {
		reply, err = ipc.line_call(at, cmd, reply_buf[:])
		if err.kind != .None || reply != "err busy\n" || attempt == WINDOW_BUSY_TRIES - 1 do break
		time.sleep(backoff)
		backoff *= 2
	}
	if err.kind == .No_Server do return "window: the GUI is not running"
	if err.kind != .None do return fmt.tprintf("window: %s", err.reason if len(err.reason) > 0 else ipc.error_message(err))
	ok, code, msg, _, well_formed := ctrl_feat.control_split_reply(reply)
	if well_formed && ok do return ""
	if len(msg) > 0 do return fmt.tprintf("window: %s", msg)
	if len(code) > 0 do return fmt.tprintf("window: %s", code)
	return "window: the GUI gave a malformed reply"
}
