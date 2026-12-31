package term

// Layout tab and view operations served over Term.app's control socket (app path).
// Part of Tier 3 Application Shell (src/app/term/*).

import "core:encoding/json"
import "core:fmt"
import "core:strings"

import ctrl_feat "../../features/control"
import client_feat "../../features/session_client"
import mux_feat "../../features/multiplexer"
import tabs_feat "../../features/tabs"
import chrome_splits "../../../packages/splits"

// View_Json: what `view ls --json` answers. A pane is listed as the session
// it shows; surfaces (OSC 8400) the program made sit under their session.
View_Json :: struct {
	view: u32,
	tabs: []View_Tab_Json,
}
View_Tab_Json :: struct {
	id:       u32,
	title:    string,
	active:   bool,
	group:    u32, // 0 = none
	sessions: []View_Session_Json,
}
View_Session_Json :: struct {
	session:  u32,
	peer:     string, // "" = this machine's core
	lost:     bool,   // its peer's bridge is down
	focused:  bool,
	zoomed:   bool,
	surfaces: []View_Surface_Json,
}
View_Surface_Json :: struct {
	id:    u16,
	title: string,
}

// control_view_tabs: the window's tabs as View_Json rows (temp allocator).
control_view_tabs :: proc(app: ^Term_App) -> []View_Tab_Json {
	act_idx, _ := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	tabs := make([]View_Tab_Json, len(app.tabs_mgr.entries), context.temp_allocator)
	for &tab, i in app.tabs_mgr.entries {
		pane_ids := make([dynamic]u32, context.temp_allocator)
		chrome_splits.split_tree_collect_pane_ids(tab.split_tree, &pane_ids)
		sessions := make([dynamic]View_Session_Json, context.temp_allocator)
		for pid in pane_ids {
			p := mux_feat.multiplexer_get_pane(&app.mux, pid)
			if p == nil || p.session == nil || p.surface_id != 0 do continue
			sid, peer := client_feat.client_set_session(&app.clients, p.session)
			surfaces := make([dynamic]View_Surface_Json, context.temp_allocator)
			for &sp in app.mux.panes do if sp.session == p.session && sp.surface_id != 0 {
				append(&surfaces, View_Surface_Json{id = sp.surface_id, title = app_pane_title(app, sp.id, "")})
			}
			append(&sessions, View_Session_Json{
				session = sid, peer = peer, lost = client_feat.client_set_lost(&app.clients, p.session),
				focused = pid == app.mux.focused_pane_id, zoomed = pid == app.mux.zoomed_pane_id, surfaces = surfaces[:],
			})
		}
		raw_title := string(tab.title_buf[:tab.title_len])
		view_title := peer_title_for(&app.mux, &app.clients, app_tab_tiled_pane(app, &tab), raw_title) if tab.custom_title else raw_title
		tabs[i] = {id = tab.id, title = view_title, active = i == act_idx, group = tab.group_id, sessions = sessions[:]}
	}
	return tabs
}

control_op_view_ls :: proc(app: ^Term_App, tree, as_json: bool, b: ^strings.Builder) -> bool {
	tabs := control_view_tabs(app)
	if as_json {
		data, err := json.marshal(View_Json{view = 1, tabs = tabs}, allocator = context.temp_allocator)
		if err != nil {
			ctrl_feat.control_write_err(b, .Internal, "cannot write the view as JSON")
			return false
		}
		ctrl_feat.control_write_ok(b)
		strings.write_string(b, string(data))
		strings.write_byte(b, '\n')
		return false
	}
	ctrl_feat.control_write_ok(b)
	if !tree {
		pane_count := 0
		for tab in tabs do pane_count += len(tab.sessions)
		fmt.sbprintf(b, "VIEW\tTABS\tSESSIONS\tACTIVE\n1\t%d\t%d\tyes\n", len(tabs), pane_count)
		return false
	}
	fmt.sbprintf(b, "view 1 (active)\n")
	for tab, i in tabs {
		fmt.sbprintf(b, "  tab %d [id=%d] %q%s\n", i + 1, tab.id, tab.title, " (active)" if tab.active else "")
		for s in tab.sessions {
			fmt.sbprintf(b, "    session %d", s.session)
			if s.peer != "" do fmt.sbprintf(b, " peer %s%s", s.peer, " (lost)" if s.lost else "")
			if s.zoomed do fmt.sbprintf(b, " (zoomed)")
			if s.focused do fmt.sbprintf(b, " (focused)")
			fmt.sbprintf(b, "\n")
			for sf in s.surfaces do fmt.sbprintf(b, "      surface %d %q\n", sf.id, sf.title)
		}
	}
	return false
}

// control_op_tab_new opens a tab with session_id, or a new shell (0); a
// session already shown here is focused instead (one pane per session) unless
// no_focus is set. The answer is the tab's id.
control_op_tab_new :: proc(app: ^Term_App, view_id, session_id: u32, group_ref: string, b: ^strings.Builder, peer := "", no_focus := false) -> bool {
	if !control_check_view(view_id, b) do return false
	target_group: ^tabs_feat.Tab_Group
	if len(group_ref) > 0 {
		g, found := control_group_ref(app, group_ref, b)
		if !found do return false
		target_group = g
	}
	if session_id > 0 {
		if shown := control_shown_pane(app, session_id, peer); shown != nil {
			if target_group != nil {
				ctrl_feat.control_write_err(b, .Bad_Request, fmt.tprintf("session %d is already shown: move its tab with tab <t> move --group", session_id))
				return false
			}
			tab_idx := app_tab_of_pane(app, shown.id)
			if tab_idx >= 0 {
				if !no_focus do control_focus_pane(app, tab_idx, shown.id)
				ctrl_feat.control_write_ok(b)
				fmt.sbprintf(b, "%d\n", app.tabs_mgr.entries[tab_idx].id)
				return !no_focus
			}
		}
	}
	pane_id: u32
	if session_id > 0 {
		p, _, attached := _control_attach_session(app, session_id, peer, b)
		if !attached do return false
		pane_id = p
	} else {
		new_p, spawn_ok := app_spawn_terminal_pane(app, 24, 80)
		if !spawn_ok {
			ctrl_feat.control_write_err(b, .Internal, "failed to spawn terminal pane")
			return false
		}
		pane_id = new_p
	}
	title := app_peer_title(app, pane_id, app_pane_title(app, pane_id, "Shell"))
	tab_id, new_tab_idx := tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, title, pane_id)
	if target_group != nil do _ = tabs_feat.tabs_manager_assign_tab_group(&app.tabs_mgr, tab_id, target_group.id, true)
	_ = app_sync_tabs_group(app)
	cur_idx := tabs_feat.tabs_manager_tab_index(&app.tabs_mgr, tab_id)
	if cur_idx < 0 do cur_idx = new_tab_idx
	if no_focus {
		if cur_idx >= 0 && cur_idx < len(app.tabs_mgr.entries) {
			_ = app_sync_tab_winsize(app, &app.tabs_mgr.entries[cur_idx])
		}
		app_mark_chrome_dirty(app)
	} else {
		if cur_idx >= 0 do app_select_tab(app, cur_idx)
		app_show_window(app)
	}
	ctrl_feat.control_write_ok(b)
	fmt.sbprintf(b, "%d\n", tab_id)
	return true
}

control_op_tab_rename :: proc(app: ^Term_App, tab_id: u32, name: string, auto: bool, b: ^strings.Builder) -> bool {
	target_idx := -1
	if tab_id > 0 {
		for &tab, i in app.tabs_mgr.entries {
			if tab.id == tab_id {
				target_idx = i
				break
			}
		}
	} else {
		target_idx, _ = tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	}
	if target_idx < 0 || target_idx >= len(app.tabs_mgr.entries) {
		ctrl_feat.control_write_err(b, .Not_Found, "no such tab")
		return false
	}
	if auto {
		tabs_feat.tabs_manager_set_custom_title(&app.tabs_mgr, target_idx, "")
	} else {
		tabs_feat.tabs_manager_set_custom_title(&app.tabs_mgr, target_idx, name)
	}
	app_mark_chrome_dirty(app)
	ctrl_feat.control_write_ok(b)
	return true
}

control_op_tab_move :: proc(app: ^Term_App, tab_id: u32, target_idx: int, b: ^strings.Builder) -> bool {
	from_idx := -1
	for &tab, i in app.tabs_mgr.entries {
		if tab.id == tab_id {
			from_idx = i
			break
		}
	}
	if from_idx < 0 && int(tab_id) < len(app.tabs_mgr.entries) {
		from_idx = int(tab_id)
	}
	if from_idx < 0 || from_idx >= len(app.tabs_mgr.entries) {
		ctrl_feat.control_write_err(b, .Not_Found, "no such tab")
		return false
	}
	if !tabs_feat.tabs_manager_move_tab(&app.tabs_mgr, from_idx, target_idx) {
		ctrl_feat.control_write_err(b, .Bad_Request, "cannot move tab")
		return false
	}
	app_select_tab(app, app.tabs_mgr.active_idx)
	ctrl_feat.control_write_ok(b)
	return true
}
