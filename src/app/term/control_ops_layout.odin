package term

// Layout tab and view operations served over Term.app's control socket (app path).
// Part of Tier 3 Application Shell (src/app/term/*).

import "core:fmt"
import "core:strings"

import ctrl_feat "../../features/control"
import client_feat "../../features/session_client"
import mux_feat "../../features/multiplexer"
import tabs_feat "../../features/tabs"
import chrome_splits "../../../packages/ui/splits"
import chrome_render "../../../packages/composer/chrome_gpu"

control_op_view_ls :: proc(app: ^Term_App, tree: bool, b: ^strings.Builder) -> bool {
	ctrl_feat.control_write_ok(b)
	tab_count := len(app.tabs_mgr.entries)
	pane_count := len(app.mux.panes)
	if !tree {
		fmt.sbprintf(b, "VIEW\tTABS\tPANES\tACTIVE\n1\t%d\t%d\tyes\n", tab_count, pane_count)
		return false
	}
	fmt.sbprintf(b, "view 1 (active)\n")
	act_idx, _ := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	for &tab, i in app.tabs_mgr.entries {
		tab_title := string(tab.title_buf[:tab.title_len])
		active_str := " (active)" if i == act_idx else ""
		fmt.sbprintf(b, "  tab %d [id=%d] %q%s\n", i + 1, tab.id, tab_title, active_str)
		pane_ids: [dynamic]u32
		defer delete(pane_ids)
		chrome_splits.split_tree_collect_pane_ids(tab.split_tree, &pane_ids)
		for pid in pane_ids {
			p := mux_feat.multiplexer_get_pane(&app.mux, pid)
			sid: u32 = 0
			if p != nil && p.session != nil do sid = client_feat.client_session_id(&app.client, p.session)
			focused_str := " (focused)" if pid == app.mux.focused_pane_id else ""
			fmt.sbprintf(b, "    pane %d session %d%s\n", pid, sid, focused_str)
		}
	}
	return false
}

control_op_tab_new :: proc(app: ^Term_App, view_id, session_id, gid: u32, gname, principal: string, b: ^strings.Builder) -> bool {
	if !control_check_view(view_id, b) do return false
	target_group, ok := _control_tab_new_group(app, gid, gname, principal, b)
	if !ok do return false
	if len(principal) > 0 && session_id == 0 {
		ctrl_feat.control_write_err(b, .Bad_Request, "a remote guest needs a session")
		return false
	}
	pane_id: u32
	if session_id > 0 {
		p, _, attached := _control_attach_session(app, session_id, b)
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
	title := app_pane_title(app, pane_id, "Shell")
	tab_id, new_tab_idx := tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, title, pane_id)
	if target_group != nil do _ = tabs_feat.tabs_manager_assign_tab_group(&app.tabs_mgr, tab_id, target_group.id, true)
	_ = app_sync_tabs_group(app)
	if new_tab_idx >= 0 do app_select_tab(app, new_tab_idx)
	app_show_window(app)
	ctrl_feat.control_write_ok(b)
	fmt.sbprintf(b, "%d\n", tab_id)
	return true
}

@(private = "file")
_control_tab_new_group :: proc(app: ^Term_App, gid: u32, gname, principal: string, b: ^strings.Builder) -> (g: ^tabs_feat.Tab_Group, ok: bool) {
	if len(principal) == 0 {
		if gid > 0 || len(gname) > 0 {
			g = control_find_group(app, gid, gname)
			if g == nil {
				ctrl_feat.control_write_err(b, .Not_Found, "no such group")
				return nil, false
			}
		}
		return g, true
	}
	g = control_guest_group(app, principal)
	if g == nil {
		ctrl_feat.control_write_err(b, .Bad_Request, "create a group first")
		return nil, false
	}
	if gid > 0 || len(gname) > 0 {
		_, ok = control_guest_guard_group(app, principal, gid, gname, b)
		if !ok do return nil, false
	}
	return g, true
}

control_op_tab_close :: proc(app: ^Term_App, tab_id: u32, principal: string, b: ^strings.Builder) -> bool {
	if len(principal) > 0 {
		if _, ok := control_guest_tab_index(app, principal, tab_id, b); !ok do return false
	}
	target_idx := -1
	if tab_id > 0 {
		for &tab, i in app.tabs_mgr.entries {
			if tab.id == tab_id {
				target_idx = i
				break
			}
		}
		if target_idx < 0 {
			ctrl_feat.control_write_err(b, .Not_Found, "no such tab")
			return false
		}
	} else {
		target_idx, _ = tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	}
	if target_idx < 0 || target_idx >= len(app.tabs_mgr.entries) {
		ctrl_feat.control_write_err(b, .Not_Found, "no active tab")
		return false
	}
	control_detach_tab(app, target_idx)
	ctrl_feat.control_write_ok(b)
	return true
}

control_op_tab_rename :: proc(app: ^Term_App, tab_id: u32, name: string, auto: bool, principal: string, b: ^strings.Builder) -> bool {
	if len(principal) > 0 {
		if _, ok := control_guest_tab_index(app, principal, tab_id, b); !ok do return false
	}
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
	chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
	ctrl_feat.control_write_ok(b)
	return true
}

control_op_tab_move :: proc(app: ^Term_App, tab_id: u32, target_idx: int, principal: string, b: ^strings.Builder) -> bool {
	if len(principal) > 0 {
		if _, ok := control_guest_tab_index(app, principal, tab_id, b); !ok do return false
	}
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
