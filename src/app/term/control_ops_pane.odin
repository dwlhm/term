package term

// Pane operations and session detach served over Term.app's control socket.
// Part of Tier 3 Application Shell (src/app/term/*).

import "core:fmt"
import "core:strings"

import proto "../../../packages/session_wire"
import ctrl_feat "../../features/control"
import rt "../../features/session_runtime"
import sess_feat "../../features/session"
import client_feat "../../features/session_client"
import mux_feat "../../features/multiplexer"
import tabs_feat "../../features/tabs"
import damage "../../../packages/vt/damage"
import chrome_splits "../../../packages/splits"
import hl "../../../packages/headless"

// _control_prepare_pane makes a pane that is in no tab yet: of session_id, or of a new shell (0).
_control_prepare_pane :: proc(app: ^Term_App, session_id: u32, peer: string, b: ^strings.Builder) -> (pane_id: u32, sess: ^sess_feat.Terminal_Session, ok: bool) {
	if session_id > 0 do return _control_attach_session(app, session_id, peer, b)
	new_p, spawn_ok := app_spawn_terminal_pane(app, 24, 80)
	if !spawn_ok {
		ctrl_feat.control_write_err(b, .Internal, "failed to spawn terminal pane")
		return 0, nil, false
	}
	return new_p, nil, true
}

// control_op_pane_split splits target_pane (in tab tab_idx) and shows
// session_id there, or a new shell (0); the answer is the tab's id.
control_op_pane_split :: proc(app: ^Term_App, tab_idx: int, target_pane: u32, dir: ctrl_feat.Split_Dir, ratio: f32, session_id: u32, peer: string, b: ^strings.Builder, no_focus := false) -> bool {
	tab := &app.tabs_mgr.entries[tab_idx]
	pane_id, sess, ok := _control_prepare_pane(app, session_id, peer, b)
	if !ok do return false
	target_leaf := chrome_splits.split_tree_find_leaf(tab.split_tree, target_pane)
	if target_leaf == nil do target_leaf = chrome_splits.split_tree_find_leaf(tab.split_tree, app_tab_tiled_pane(app, tab)) // a popup's session
	kind: chrome_splits.Split_Kind = .Horizontal if dir == .Horizontal else .Vertical
	r := ratio if (ratio > 0.0 && ratio < 1.0) else 0.5
	chrome_splits.split_node_split(target_leaf, kind, r, pane_id, app.tabs_mgr.allocator)
	if !no_focus {
		mux_feat.multiplexer_focus_pane(&app.mux, pane_id)
		tab.active_pane_id = pane_id
	}
	app.last_title_sync = {}
	act_idx, _ := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	if tab_idx == act_idx {
		app_sync_layout_and_winsize(app, true)
	} else {
		_ = app_sync_tab_winsize(app, tab)
	}
	if sess != nil do damage.damage_mark_all(&sess.term.damage)
	app_mark_chrome_dirty(app)
	if !no_focus do app_show_window(app)
	ctrl_feat.control_write_ok(b)
	fmt.sbprintf(b, "%d\n", tab.id)
	return true
}

control_op_pane_swap :: proc(app: ^Term_App, a, b: u32, sb: ^strings.Builder) -> bool {
	if a == 0 || b == 0 || a == b {
		ctrl_feat.control_write_err(sb, .Bad_Request, "invalid pane ids")
		return false
	}
	leaf_a, leaf_b: ^chrome_splits.Split_Node
	for &tab in app.tabs_mgr.entries {
		if leaf_a == nil do leaf_a = chrome_splits.split_tree_find_leaf(tab.split_tree, a)
		if leaf_b == nil do leaf_b = chrome_splits.split_tree_find_leaf(tab.split_tree, b)
	}
	if leaf_a == nil || leaf_b == nil {
		ctrl_feat.control_write_err(sb, .Not_Found, "pane not found")
		return false
	}
	leaf_a.pane_id = b
	leaf_b.pane_id = a
	app_sync_layout_and_winsize(app, true)
	app_mark_chrome_dirty(app)
	ctrl_feat.control_write_ok(sb)
	return true
}

control_detach_tab :: proc(app: ^Term_App, tab_idx: int) {
	if app == nil || tab_idx < 0 || tab_idx >= len(app.tabs_mgr.entries) do return
	app_drop_tab_popups(app, app.tabs_mgr.entries[tab_idx].id, false)
	pane_ids: [dynamic]u32
	defer delete(pane_ids)
	chrome_splits.split_tree_collect_pane_ids(app.tabs_mgr.entries[tab_idx].split_tree, &pane_ids)
	for pid in pane_ids {
		if cp := mux_feat.multiplexer_get_pane(&app.mux, pid); cp != nil && cp.session != nil {
			sess_feat.session_provider_release(&app.mux.provider, cp.session, false)
			cp.session = nil
		}
		terminal_view_release_pane(&app.term_view, pid)
		mux_feat.multiplexer_close_pane(&app.mux, pid, false)
	}
	tabs_feat.tabs_manager_close_tab(&app.tabs_mgr, tab_idx)
	if len(app.tabs_mgr.entries) == 0 do _ = app_spawn_default_tab(app)
	act_idx, active_tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	if act_idx >= 0 && active_tab != nil && active_tab.active_pane_id != 0 {
		mux_feat.multiplexer_focus_pane(&app.mux, active_tab.active_pane_id)
	}
	app_sync_layout_and_winsize(app, true)
}

control_detach_pane :: proc(app: ^Term_App, pane_id: u32) {
	if app == nil || pane_id == 0 do return
	if mux_feat.pane_is_popup_session(mux_feat.multiplexer_get_pane(&app.mux, pane_id)) {
		app_close_popup_session(app, pane_id, false)
		return
	}
	if cp := mux_feat.multiplexer_get_pane(&app.mux, pane_id); cp != nil && cp.session != nil {
		sess_feat.session_provider_release(&app.mux.provider, cp.session, false)
		cp.session = nil
	}
	terminal_view_release_pane(&app.term_view, pane_id)
	found_tab_idx := -1
	for i in 0..<len(app.tabs_mgr.entries) {
		tab := &app.tabs_mgr.entries[i]
		if chrome_splits.split_tree_find_leaf(tab.split_tree, pane_id) != nil {
			found_tab_idx = i
			break
		}
	}
	if found_tab_idx >= 0 {
		tab := &app.tabs_mgr.entries[found_tab_idx]
		_ = chrome_splits.split_tree_remove_pane(&tab.split_tree, pane_id, app.tabs_mgr.allocator)
		if tab.split_tree == nil {
			mux_feat.multiplexer_close_pane(&app.mux, pane_id, false)
			control_detach_tab(app, found_tab_idx)
			return
		}
		if tab.active_pane_id == pane_id {
			if leaf := chrome_splits.split_tree_first_leaf(tab.split_tree); leaf != nil {
				tab.active_pane_id = leaf.pane_id
				mux_feat.multiplexer_focus_pane(&app.mux, tab.active_pane_id)
			}
		}
	}
	mux_feat.multiplexer_close_pane(&app.mux, pane_id, false)
	app_sync_layout_and_winsize(app, true)
}

// _control_attach_session shows session id of peer ("" = this machine) in a
// new pane; a peer's client is opened when none is.
_control_attach_session :: proc(app: ^Term_App, id: u32, peer: string, b: ^strings.Builder) -> (pane_id: u32, sess: ^sess_feat.Terminal_Session, ok: bool) {
	c := &app.clients.local
	if peer != "" {
		if problem := rt.peer_name_problem(peer); problem != "" {
			ctrl_feat.control_write_err(b, .Bad_Request, problem)
			return 0, nil, false
		}
		c = client_feat.client_set_open_peer(&app.clients, peer)
		if c == nil {
			ctrl_feat.control_write_err(b, .Not_Found, fmt.tprintf("no link to peer %s", peer))
			return 0, nil, false
		}
	}
	if entry := sess_feat.session_registry_find(&app.session_reg, id, peer); entry != nil && entry.state == .Exit {
		ctrl_feat.control_write_err(b, .Exited, "session has exited")
		return 0, nil, false
	}
	size := proto.Size_Msg{cols = 80, rows = 24}
	sess = client_feat.client_attach(c, {id = id, size = size})
	if sess == nil {
		ctrl_feat.control_write_err(b, .Internal, "failed to attach session")
		return 0, nil, false
	}
	hl.model_set_clipboard_sink(sess, _app_osc_52_sink, rawptr(&app.clipboard))
	pane_id = mux_feat.multiplexer_add_terminal_pane(&app.mux, sess)
	_ = sess_feat.session_registry_remove(&app.session_reg, id, peer)
	return pane_id, sess, true
}
