package term

// Control Socket Bridge for Term.app (app path).
// Part of Tier 3 Application Shell (src/app/term/*).
//
// Invariant: the owner side runs entirely on the UI thread inside app_run and
// never blocks (a .Line Server queues lines under its mutex and writes on its
// own IO thread). Every request gets exactly one reply.

import "core:fmt"
import "core:strings"

import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"
import ctrl_feat "../../features/control"

app_control_start :: proc(app: ^Term_App) -> plat_ipc.Error {
	if app == nil do return {kind = .Bad_Opts, reason = "no application"}
	buf: [256]u8
	at, perr := rt.control_endpoint(buf[:])
	if perr.kind != .None do return perr
	return plat_ipc.server_open_thread(&app.control, at, rt.control(), app_wakeup_callback, app, {framing = .Line})
}

app_control_poll :: proc(app: ^Term_App) -> (dirty: bool) {
	if app == nil do return false
	for ev in plat_ipc.server_next(&app.control) {
		#partial switch e in ev {
		case plat_ipc.Server_Down:
			plat_ipc.server_close(&app.control)
			reason := e.err.reason if len(e.err.reason) > 0 else plat_ipc.error_message(e.err)
			fmt.eprintf("term: control socket closed (%s)\n", reason)
		case plat_ipc.Request:
			changed := _control_answer(app, e)
			dirty = dirty || changed
		}
	}
	return dirty
}

@(private = "file")
_control_answer :: proc(app: ^Term_App, req: plat_ipc.Request) -> (dirty: bool) {
	req := req
	b := strings.builder_make(context.temp_allocator)
	if rt.pid_is_confined(req.pid) {
		ctrl_feat.control_write_err(&b, .Bad_Request, "confined sessions cannot use the window control socket")
		text := strings.to_string(b)
		plat_ipc.reply(&app.control, req, transmute([]u8)text)
		return false
	}
	parsed, perr := ctrl_feat.control_parse_request(plat_ipc.request_line(&req))
	if perr != .None {
		ctrl_feat.control_write_err(&b, .Bad_Request, ctrl_feat.control_parse_error_message(perr))
	} else {
		dirty = _control_dispatch(app, parsed, &b)
		// The CLI is the window's helper: what changes the window brings it
		// to the front; reading it, reloading the config, and --no-focus do not.
		#partial switch parsed.verb {
		case .Ping, .View_Ls, .Group_Ls, .Popup_Ls, .App_Reload:
		case:
			if !parsed.no_focus && strings.has_prefix(strings.to_string(b), "ok") do app_show_window(app)
		}
	}
	text := strings.to_string(b)
	plat_ipc.reply(&app.control, req, transmute([]u8)text)
	return dirty
}

@(private = "file")
_control_dispatch :: proc(app: ^Term_App, req: ctrl_feat.Control_Request, b: ^strings.Builder) -> (dirty: bool) {
	switch req.verb {
	case .Ping:
		ctrl_feat.control_write_ok(b)
		fmt.sbprintf(b, "term %s\n", VERSION)
	case .App_Reload:
		if !app_reload_config(app) {
			ctrl_feat.control_write_err(b, .Bad_Request, "config.json5 did not load; the old config stays")
			return false
		}
		ctrl_feat.control_write_ok(b)
		return true
	case .View_Ls:
		return control_op_view_ls(app, req.tree, req.json, b)
	case .Group_New:
		return control_op_group_new(app, req.name, req.view_id, b)
	case .Group_Ls:
		return control_op_group_ls(app, req.json, b)
	case .Group_Rename, .Group_Close:
		g, found := control_group_ref(app, req.group, b)
		if !found do return false
		if req.verb == .Group_Close do return control_op_group_close(app, g.id, "", b)
		return control_op_group_rename(app, g.id, "", req.name, b)
	case .Tab_New:
		return control_op_tab_new(app, req.view_id, req.session_id, req.group, b, req.peer, req.no_focus)
	case .Tab_Close, .Tab_Detach, .Tab_Select, .Tab_Rename, .Tab_Move, .Tab_Ungroup:
		return control_op_tab(app, req, b)
	case .Session_Attach, .Session_Focus, .Session_Zoom, .Session_Detach, .Session_Close, .Session_Swap, .Session_Split:
		return control_op_session(app, req, b)
	case .Popup_New:
		return control_op_popup_new(app, req.name, req.session_id, b)
	case .Popup_Ls:
		return control_op_popup_ls(app, req.json, b)
	case .Popup_Close:
		return control_op_popup_close(app, req.session_id, b)
	}
	return dirty
}

app_control_stop :: proc(app: ^Term_App) {
	if app == nil do return
	plat_ipc.server_close(&app.control)
}
