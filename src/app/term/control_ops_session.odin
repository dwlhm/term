package term

// Control requests that name their target: a tab or group by id, title or
// name, or "." (the active one), and a session by its core id (0 = the
// focused pane's). Term.app resolves them when it runs the request, so the
// state it reads is the state it changes. A name that matches more than once
// is refused with the candidates, never guessed.
//
// Panes are not a thing of their own here: each shows one session of this
// machine's core, so a pane is reached through its session, and a session is
// shown in at most one pane of the window (attaching a shown one focuses it).

import "core:fmt"
import "core:strings"
import decimal "../../../packages/decimal"
import ctrl_feat "../../features/control"
import client_feat "../../features/session_client"
import mux_feat "../../features/multiplexer"
import tabs_feat "../../features/tabs"

// control_tab_ref: the index of the tab ref names: an id first, else a title
// (a title of digits too); false (error written) when none or more than one
// matches.
control_tab_ref :: proc(app: ^Term_App, ref: string, b: ^strings.Builder) -> (idx: int, ok: bool) {
	if ref == "." {
		idx, _ = tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
		if idx < 0 {
			ctrl_feat.control_write_err(b, .Not_Found, "no active tab")
			return -1, false
		}
		return idx, true
	}
	if id, is_id := decimal.parse_u32(ref); is_id {
		for &tab, i in app.tabs_mgr.entries do if tab.id == id do return i, true
		// no such id: a title made of digits is read next
	}
	n := 0
	ids := strings.builder_make(context.temp_allocator)
	for &tab, i in app.tabs_mgr.entries {
		if string(tab.title_buf[:tab.title_len]) != ref do continue
		fmt.sbprintf(&ids, "%s%d", ", " if n > 0 else "", tab.id)
		idx = i
		n += 1
	}
	switch {
	case n == 0:
		ctrl_feat.control_write_err(b, .Not_Found, fmt.tprintf("no tab with id or title %q", ref))
		return -1, false
	case n > 1:
		ctrl_feat.control_write_err(b, .Bad_Request, fmt.tprintf("tab title %q is ambiguous: ids %s", ref, strings.to_string(ids)))
		return -1, false
	}
	return idx, true
}

// control_group_ref: the group ref names ("." = the active tab's group).
control_group_ref :: proc(app: ^Term_App, ref: string, b: ^strings.Builder) -> (g: ^tabs_feat.Tab_Group, ok: bool) {
	if ref == "." {
		_, tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
		if tab != nil && tab.group_id != 0 do g = tabs_feat.tabs_manager_find_group(&app.tabs_mgr, tab.group_id)
		if g == nil do ctrl_feat.control_write_err(b, .Not_Found, "the active tab is in no group")
		return g, g != nil
	}
	if id, is_id := decimal.parse_u32(ref); is_id {
		if g = tabs_feat.tabs_manager_find_group(&app.tabs_mgr, id); g != nil do return g, true
		// no such id: a name made of digits is read next
	}
	n := 0
	ids := strings.builder_make(context.temp_allocator)
	for &cand in app.tabs_mgr.groups {
		if tabs_feat.group_name(&cand) != ref do continue
		fmt.sbprintf(&ids, "%s%d", ", " if n > 0 else "", cand.id)
		g = &cand
		n += 1
	}
	switch {
	case n == 0:
		ctrl_feat.control_write_err(b, .Not_Found, fmt.tprintf("no group with id or name %q", ref))
		return nil, false
	case n > 1:
		ctrl_feat.control_write_err(b, .Bad_Request, fmt.tprintf("group name %q is ambiguous: ids %s", ref, strings.to_string(ids)))
		return nil, false
	}
	return g, true
}

// control_shown_pane: the pane showing session id of peer ("" = this
// machine) in this window (its main screen), nil when none.
control_shown_pane :: proc(app: ^Term_App, id: u32, peer := "") -> ^mux_feat.Pane_Entry {
	for &p in app.mux.panes {
		if p.session == nil || p.surface_id != 0 do continue
		if sid, from := client_feat.client_set_session(&app.clients, p.session); sid == id && from == peer do return &p
	}
	return nil
}

// control_session_pane: the pane of session id (0 = the focused pane) and its
// tab; false (error written) when it is not shown in this window.
control_session_pane :: proc(app: ^Term_App, id: u32, b: ^strings.Builder, peer := "") -> (p: ^mux_feat.Pane_Entry, tab_idx: int, ok: bool) {
	p = mux_feat.multiplexer_get_focused_pane(&app.mux) if id == 0 else control_shown_pane(app, id, peer)
	if p != nil && p.surface_id != 0 {
		// A focused surface (OSC 8400) belongs to its session: act on the
		// session's own pane, never on the program's surface.
		root: ^mux_feat.Pane_Entry
		for &cand in app.mux.panes do if cand.session == p.session && cand.surface_id == 0 { root = &cand; break }
		p = root
	}
	if p == nil {
		msg := "no pane is focused" if id == 0 else fmt.tprintf("session %d%s is not shown in this window", id, fmt.tprintf(" of peer %s", peer) if peer != "" else "")
		ctrl_feat.control_write_err(b, .Not_Found, msg)
		return nil, -1, false
	}
	tab_idx = app_tab_of_pane(app, p.id)
	if tab_idx < 0 {
		ctrl_feat.control_write_err(b, .Internal, "the pane is in no tab")
		return nil, -1, false
	}
	return p, tab_idx, true
}

// control_focus_pane shows tab_idx and focuses pane_id in it.
control_focus_pane :: proc(app: ^Term_App, tab_idx: int, pane_id: u32) {
	app_select_tab(app, tab_idx)
	mux_feat.multiplexer_focus_pane(&app.mux, pane_id)
	app.tabs_mgr.entries[tab_idx].active_pane_id = pane_id
	app.last_title_sync = {}
	app_sync_layout_and_winsize(app, true)
	app_mark_chrome_dirty(app)
	app_show_window(app)
}

// control_op_session runs a session verb; the answer names the session's tab.
control_op_session :: proc(app: ^Term_App, req: ctrl_feat.Control_Request, b: ^strings.Builder) -> bool {
	// A peeked session is in no tab, so for these verbs it is a background session again.
	if app.peek.active && (req.session_id == 0 || app_peek_shows(app, req.session_id, req.peer) || app_peek_shows(app, req.other_id, req.peer)) {
		app_peek_close(app)
	}
	if req.verb == .Session_Attach {
		if req.session_id == 0 {
			ctrl_feat.control_write_err(b, .Bad_Request, "attach needs a session id")
			return false
		}
		if control_shown_pane(app, req.session_id, req.peer) == nil do return control_op_tab_new(app, 0, req.session_id, "", b, req.peer)
	}
	p, tab_idx, ok := control_session_pane(app, req.session_id, b, req.peer)
	if !ok do return false
	#partial switch req.verb {
	case .Session_Attach, .Session_Focus:
		control_focus_pane(app, tab_idx, p.id)
	case .Session_Zoom:
		if mux_feat.pane_is_popup_session(p) {
			ctrl_feat.control_write_err(b, .Bad_Request, "a popup cannot be zoomed")
			return false
		}
		control_focus_pane(app, tab_idx, p.id)
		_ = mux_feat.multiplexer_toggle_zoom(&app.mux, p.id)
		app_sync_layout_and_winsize(app, true)
	case .Session_Detach:
		control_detach_pane(app, p.id)
		ctrl_feat.control_write_ok(b)
		return true
	case .Session_Close:
		app_request_close_pane(app, p.id) // the window's close flow: a dialog when it asks
		ctrl_feat.control_write_ok(b)
		return true
	case .Session_Swap:
		other := control_shown_pane(app, req.other_id, req.peer)
		if other == nil {
			ctrl_feat.control_write_err(b, .Not_Found, fmt.tprintf("session %d%s is not shown in this window", req.other_id, fmt.tprintf(" of peer %s", req.peer) if req.peer != "" else ""))
			return false
		}
		return control_op_pane_swap(app, p.id, other.id, b)
	case .Session_Split:
		if req.other_id > 0 && control_shown_pane(app, req.other_id, req.peer) != nil {
			ctrl_feat.control_write_err(b, .Bad_Request, fmt.tprintf("session %d is already shown: focus it instead", req.other_id))
			return false
		}
		return control_op_pane_split(app, tab_idx, p.id, req.split_dir, req.ratio, req.other_id, req.peer, b, req.no_focus)
	}
	ctrl_feat.control_write_ok(b)
	fmt.sbprintf(b, "%d\n", app.tabs_mgr.entries[tab_idx].id)
	return true
}

// control_op_tab runs a verb on an existing tab.
control_op_tab :: proc(app: ^Term_App, req: ctrl_feat.Control_Request, b: ^strings.Builder) -> bool {
	idx, ok := control_tab_ref(app, req.tab, b)
	if !ok do return false
	tab_id := app.tabs_mgr.entries[idx].id
	#partial switch req.verb {
	case .Tab_Close:
		app_request_close_tabs(app, idx) // the window's close flow: a dialog when it asks
	case .Tab_Detach:
		control_detach_tab(app, idx)
	case .Tab_Select:
		app_select_tab(app, idx)
		app_show_window(app)
	case .Tab_Rename:
		return control_op_tab_rename(app, tab_id, req.name, req.auto_rename, b)
	case .Tab_Ungroup:
		return control_op_tab_ungroup(app, tab_id, b)
	case .Tab_Move:
		if len(req.group) == 0 do return control_op_tab_move(app, tab_id, req.index, b)
		g, found := control_group_ref(app, req.group, b)
		if !found do return false
		return control_op_tab_move_group(app, tab_id, g.id, "", b)
	}
	ctrl_feat.control_write_ok(b)
	return true
}
