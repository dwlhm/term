package cli

// A session reference is either a numeric id or the exact name of a live
// session. Names come from MSG_LIST; an id never needs a lookup.

import "core:fmt"
import "core:slice"
import "core:strings"
import api "../../features/session_api"
import proto "../../../packages/session_wire"
import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"

Session_Ref_Error :: struct {
	msg:  string,
	code: int,
}

app_session_ref :: proc(c: ^plat_ipc.Client, ref: string) -> (id: u32, err: Session_Ref_Error) {
	if ref == "." {
		self_id, inside := app_agent_self_id()
		if !inside do return 0, {msg = "termctl: '.' requires $TERM_SESSION_ID (not inside a term session)", code = EXIT_USAGE}
		return self_id, {}
	}
	if v, is_id := api.api_parse_id(ref); is_id do return v, {}
	if _is_numeric(ref) do return 0, {msg = "not a session id", code = EXIT_ERROR}
	rows, call_err := api.api_ls(c, context.temp_allocator)
	if call_err.kind != .None {
		return 0, {msg = rt.error_text(call_err), code = EXIT_USAGE}
	}
	return session_ref_from_rows(rows, ref)
}

session_ref_from_rows :: proc(rows: []proto.Session_Row, ref: string) -> (id: u32, err: Session_Ref_Error) {
	if ref == "." {
		self_id, inside := app_agent_self_id()
		if !inside do return 0, {msg = "termctl: '.' requires $TERM_SESSION_ID (not inside a term session)", code = EXIT_USAGE}
		return self_id, {}
	}
	if v, is_id := api.api_parse_id(ref); is_id do return v, {}
	if _is_numeric(ref) do return 0, {msg = "not a session id", code = EXIT_ERROR}

	// A live session wins over exited ones of the same name: the core keeps
	// names unique only among live sessions.
	matches := _named(rows, ref, live = true)
	if len(matches) == 0 do matches = _named(rows, ref, live = false)
	if len(matches) == 0 {
		return 0, {msg = fmt.tprintf("no session named %s", ref), code = EXIT_ERROR}
	}
	if len(matches) > 1 {
		slice.sort(matches[:])
		return 0, {msg = fmt.tprintf(
			"name %s matches sessions %s — use the id",
			ref, _session_ids_text(matches[:]),
		), code = EXIT_USAGE}
	}
	return matches[0], {}
}

app_session_ref_fail :: proc(err: Session_Ref_Error) -> int {
	fmt.eprintln(err.msg)
	return err.code
}

// app_session_ref_cli is for verbs that have no core client open yet.
app_session_ref_cli :: proc(ref: string) -> (id: u32, code: int) {
	if ref == "." {
		self_id, inside := app_agent_self_id()
		if !inside {
			fmt.eprintln("termctl: '.' requires $TERM_SESSION_ID (not inside a term session)")
			return 0, EXIT_USAGE
		}
		return self_id, EXIT_OK
	}
	c: plat_ipc.Client
	if code = app_agent_open(&c, false); code != EXIT_OK do return
	defer plat_ipc.client_close(&c)
	resolved, err := app_session_ref(&c, ref)
	if err.code != EXIT_OK do return 0, app_session_ref_fail(err)
	return resolved, EXIT_OK
}

@(private = "file")
_named :: proc(rows: []proto.Session_Row, name: string, live: bool) -> [dynamic]u32 {
	ids := make([dynamic]u32, context.temp_allocator)
	for row in rows {
		if row.name == name && (!live || row.state != .Exit) do append(&ids, row.id)
	}
	return ids
}

@(private = "file")
_is_numeric :: proc(s: string) -> bool {
	if len(s) == 0 do return false
	for ch in s do if ch < '0' || ch > '9' do return false
	return true
}

@(private = "file")
_session_ids_text :: proc(ids: []u32) -> string {
	b := strings.builder_make(context.temp_allocator)
	for id, i in ids {
		if i > 0 do strings.write_string(&b, ", ")
		fmt.sbprintf(&b, "%d", id)
	}
	return strings.to_string(b)
}
