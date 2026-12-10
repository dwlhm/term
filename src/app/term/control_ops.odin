package term

// Control Socket Bridge for Term.app (app path).
// Part of Tier 3 Application Shell (src/app/term/*).
//
// Invariant: the owner side runs entirely on the UI thread inside app_run and
// never blocks (a .Line Server queues lines under its mutex and writes on its
// own IO thread). Every request gets exactly one reply.

import "core:fmt"
import "core:strings"

import proto "../../features/session_proto"
import plat_ipc "../../../packages/ipc"
import ctrl_feat "../../features/control"

app_control_start :: proc(app: ^Term_App) -> plat_ipc.Error {
	if app == nil do return {kind = .Bad_Opts, reason = "no application"}
	buf: [256]u8
	at, perr := proto.control_endpoint(buf[:])
	if perr.kind != .None do return perr
	return plat_ipc.server_open_thread(&app.control, at, proto.control(), app_wakeup_callback, app, {framing = .Line})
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
	parsed, perr := ctrl_feat.control_parse_request(plat_ipc.request_line(&req))
	if perr != .None {
		ctrl_feat.control_write_err(&b, .Bad_Request, ctrl_feat.control_parse_error_message(perr))
	} else if !_control_guest_allowed(parsed, &b) {
		// The guard above has already written the reply.
	} else {
		dirty = _control_dispatch(app, parsed, &b)
	}
	text := strings.to_string(b)
	plat_ipc.reply(&app.control, req, transmute([]u8)text)
	return dirty
}

@(private = "file")
_control_guest_allowed :: proc(req: ctrl_feat.Control_Request, b: ^strings.Builder) -> bool {
	if len(req.as) == 0 do return true
	if problem := ctrl_feat.control_principal_problem(req.as); problem != "" {
		ctrl_feat.control_write_err(b, .Bad_Request, problem)
		return false
	}
	if !control_guest_verb_allowed(req.verb) {
		ctrl_feat.control_write_err(b, .Forbidden, CONTROL_GUEST_FORBIDDEN)
		return false
	}
	return true
}

@(private = "file")
_control_dispatch :: proc(app: ^Term_App, req: ctrl_feat.Control_Request, b: ^strings.Builder) -> (dirty: bool) {
	#partial switch req.verb {
	case .Ping:
		ctrl_feat.control_write_ok(b)
		fmt.sbprintf(b, "term %s\n", VERSION)
	case .View_Ls:
		dirty = control_op_view_ls(app, req.tree, b)
	case .Group_New, .Group_Ls, .Group_Rename, .Group_Close:
		return _control_dispatch_group(app, req, b)
	case .Tab_New, .Tab_Close, .Tab_Rename, .Tab_Move:
		return _control_dispatch_tab(app, req, b)
	case .Pane_Split, .Pane_Close, .Pane_Swap:
		return _control_dispatch_pane(app, req, b)
	}
	return dirty
}

@(private = "file")
_control_dispatch_group :: proc(app: ^Term_App, req: ctrl_feat.Control_Request, b: ^strings.Builder) -> bool {
	#partial switch req.verb {
	case .Group_New:    return control_op_group_new(app, req.name, req.view_id, req.as, b)
	case .Group_Ls:     return control_op_group_ls(app, req.as, req.json, b)
	case .Group_Rename: return control_op_group_rename(app, req.group_id, req.group_name, req.name, req.as, b)
	case .Group_Close:  return control_op_group_close(app, req.group_id, req.group_name, req.as, b)
	}
	return false
}

@(private = "file")
_control_dispatch_tab :: proc(app: ^Term_App, req: ctrl_feat.Control_Request, b: ^strings.Builder) -> bool {
	#partial switch req.verb {
	case .Tab_New:
		return control_op_tab_new(app, req.view_id, req.session_id, req.group_id, req.group_name, req.as, b)
	case .Tab_Close:  return control_op_tab_close(app, req.tab_id, req.as, b)
	case .Tab_Rename: return control_op_tab_rename(app, req.tab_id, req.name, req.auto_rename, req.as, b)
	case .Tab_Move:
		if req.ungroup {
			return control_op_tab_ungroup(app, req.tab_id, req.as, b)
		} else if req.group_id > 0 || len(req.group_name) > 0 {
			return control_op_tab_move_group(app, req.tab_id, req.group_id, req.group_name, req.as, b)
		}
		return control_op_tab_move(app, req.tab_id, req.index, req.as, b)
	}
	return false
}

@(private = "file")
_control_dispatch_pane :: proc(app: ^Term_App, req: ctrl_feat.Control_Request, b: ^strings.Builder) -> bool {
	#partial switch req.verb {
	case .Pane_Split: return control_op_pane_split(app, req.tab_id, req.split_dir, req.ratio, req.session_id, b)
	case .Pane_Close: return control_op_pane_close(app, req.pane_id, b)
	case .Pane_Swap:  return control_op_pane_swap(app, req.pane_id, req.target_pane, b)
	}
	return false
}

app_control_stop :: proc(app: ^Term_App) {
	if app == nil do return
	plat_ipc.server_close(&app.control)
}
