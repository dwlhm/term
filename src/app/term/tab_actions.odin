package term

// Tab Actions & Tab Context Menu Handlers
// Part of Tier 3 Application Shell (src/app/term/*).

import "core:fmt"
import "core:strings"
import keymap "../../../packages/keymap"
import plat_win "../../platform/window"
import chrome_render "../../../packages/composer/chrome_gpu"
import chrome_splits "../../../packages/ui/splits"
import mux_feat "../../features/multiplexer"
import tabs_feat "../../features/tabs"
import client_feat "../../features/session_client"
import sess_feat "../../features/session"
import rt "../../features/session_runtime"
// app_close_other_tabs closes all tabs except keep_idx (one question for all).
app_close_other_tabs :: proc(app: ^Term_App, keep_idx: int) {
	if app == nil || keep_idx < 0 || keep_idx >= len(app.tabs_mgr.entries) do return
	idxs := make([dynamic]int, context.temp_allocator)
	for i in 0..<len(app.tabs_mgr.entries) do if i != keep_idx do append(&idxs, i)
	app_request_close_tabs(app, ..idxs[:])
}

// app_close_tabs_to_right closes all tabs to the right of from_idx.
app_close_tabs_to_right :: proc(app: ^Term_App, from_idx: int) {
	if app == nil || from_idx < 0 || from_idx >= len(app.tabs_mgr.entries) do return
	idxs := make([dynamic]int, context.temp_allocator)
	for i in from_idx + 1..<len(app.tabs_mgr.entries) do append(&idxs, i)
	app_request_close_tabs(app, ..idxs[:])
}

// app_tab_start_rename begins inline editing of the tab's title.
app_tab_start_rename :: proc(app: ^Term_App, tab_idx: int) {
	if app == nil || tab_idx < 0 || tab_idx >= len(app.tabs_mgr.entries) do return
	app_select_tab(app, tab_idx)
	entry := &app.tabs_mgr.entries[tab_idx]
	title := string(entry.title_buf[:entry.title_len]) if entry.title_len > 0 else "Shell"

	rename := &app.layout.tab_rename
	rename.active = true
	rename.tab_idx = tab_idx
	rename.view_offset_x = 0.0
	rename.old_title_len = min(len(title), len(rename.old_title))
	copy(rename.old_title[:rename.old_title_len], title[:rename.old_title_len])

	text_input_init(&rename.input)
	text_input_insert(&rename.input, title)
	text_input_select_all(&rename.input)

	chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
}

@(private = "file")
_app_tab_duplicate :: proc(app: ^Term_App, tab_idx: int) {
	if app == nil || tab_idx < 0 || tab_idx >= len(app.tabs_mgr.entries) do return
	app_select_tab(app, tab_idx)
	new_p, ok := app_spawn_terminal_pane(app, 24, 80)
	if !ok do return
	title := app_pane_title(app, new_p, "Shell")
	_, new_idx := tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, title, new_p)
	if new_idx >= 0 {
		app_select_tab(app, new_idx)
	}
}

@(private = "file")
_app_tab_move_to_new_window :: proc(app: ^Term_App, tab_idx: int) {
	if app == nil || tab_idx < 0 || tab_idx >= len(app.tabs_mgr.entries) || app_tab_hand_off_blocked(app, tab_idx) do return
	sess_id, peer := app_hand_off_tab_session(app, tab_idx)
	rt.spawn_self(app_attach_window_args(sess_id, peer), "")
	if len(app.tabs_mgr.entries) > 1 do app_request_close_tabs(app, tab_idx)
}

// app_hand_off_tab_session: the id of the tab's active session and the peer
// it lives on ("" = this machine), which a new window is about to show. With
// other tabs left, this window lets go of it (it keeps running, never
// killed); the last tab keeps showing it too. peer is a copy (temp).
app_hand_off_tab_session :: proc(app: ^Term_App, tab_idx: int) -> (id: u32, peer: string) {
	p := mux_feat.multiplexer_get_pane(&app.mux, app.tabs_mgr.entries[tab_idx].active_pane_id)
	if p == nil || p.session == nil do return 0, ""
	from: string
	id, from = client_feat.client_set_session(&app.clients, p.session)
	peer = strings.clone(from, context.temp_allocator) // the peer's client may close once released
	if id > 0 && len(app.tabs_mgr.entries) > 1 {
		sess_feat.session_provider_release(&app.mux.provider, p.session, false)
		p.session = nil
	}
	return id, peer
}

// app_attach_window_args: the arguments of a new window showing session id of
// peer (0 = a window with a new shell), plus extra ones.
app_attach_window_args :: proc(id: u32, peer: string, extra: ..string) -> []string {
	args := make([dynamic]string, context.temp_allocator)
	if id > 0 do append(&args, "--attach-window", fmt.tprintf("%d", id))
	if id > 0 && peer != "" do append(&args, "--attach-peer", peer)
	append(&args, ..extra)
	return args[:]
}

@(private = "file")
_app_tab_move_pane_to_new_tab :: proc(app: ^Term_App, tab_idx: int) {
	if app == nil || tab_idx < 0 || tab_idx >= len(app.tabs_mgr.entries) do return
	entry := &app.tabs_mgr.entries[tab_idx]
	if entry.split_tree == nil || entry.split_tree.kind == .Leaf do return
	pane_id := app.mux.focused_pane_id
	if chrome_splits.split_tree_find_leaf(entry.split_tree, pane_id) == nil {
		pane_id = entry.active_pane_id
	}
	if !chrome_splits.split_tree_remove_pane(&entry.split_tree, pane_id, app.tabs_mgr.allocator) do return
	if leaf := chrome_splits.split_tree_first_leaf(entry.split_tree); leaf != nil {
		entry.active_pane_id = leaf.pane_id
	}
	title := app_pane_title(app, pane_id, "Shell")
	_, new_idx := tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, title, pane_id)
	if new_idx >= 0 {
		app_select_tab(app, new_idx)
	}
	app_sync_layout_and_winsize(app, true)
	chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
}

@(private = "file")
_tab_menu_dispatch :: proc(app: ^Term_App, tab_idx, tag: int) {
	switch tag {
	case 1: app_request_close_tabs(app, tab_idx)
	case 2: app_close_other_tabs(app, tab_idx)
	case 3: app_close_tabs_to_right(app, tab_idx)
	case 4:
		app_select_tab(app, tab_idx)
		app_execute_action(app, .Pane_Split_Right)
	case 5: app_execute_action(app, .Tab_New)
	case 6: app_tab_start_rename(app, tab_idx)
	case 7: _app_tab_duplicate(app, tab_idx)
	case 8: _app_tab_move_to_new_window(app, tab_idx)
	case 9: _app_tab_move_pane_to_new_tab(app, tab_idx)
	}
}

// app_show_tab_context_menu displays an authentic native macOS NSMenu for a tab item.
app_show_tab_context_menu :: proc(app: ^Term_App, tab_idx: int, mx, my: f32) {
	if app == nil || tab_idx < 0 || tab_idx >= len(app.tabs_mgr.entries) do return

	tab_count := len(app.tabs_mgr.entries)
	has_others, has_right := tab_count > 1, tab_idx < tab_count - 1
	entry := &app.tabs_mgr.entries[tab_idx]
	can_move_pane := entry.split_tree != nil && entry.split_tree.kind != .Leaf
	can_move_tab := !app_tab_hand_off_blocked(app, tab_idx)

	path_buf: [3]keymap.Scope
	path := term_focus_path(term_focused_in_alt_screen(&app.mux), &path_buf)
	bind := proc(app: ^Term_App, path: []keymap.Scope, act: Action_Id) -> keymap.Sequence {
		seq, _ := term_action_first_binding(&app.km, act, path)
		return seq
	}

	items := []plat_win.Platform_Menu_Item{
		{title = "Rename Tab",              is_separator = false, enabled = true,          action_tag = 6},
		{title = "Duplicate Tab",           is_separator = false, enabled = true,          action_tag = 7},
		{title = "",                        is_separator = true,  enabled = false,         action_tag = 0},
		{title = "Move Tab to New Window",  is_separator = false, enabled = can_move_tab,  action_tag = 8},
		{title = "Move Pane to New Tab",    is_separator = false, enabled = can_move_pane, action_tag = 9},
		{title = "",                        is_separator = true,  enabled = false,         action_tag = 0},
		{title = "Close Tab",               binding = bind(app, path, .Tab_Close),        is_separator = false, enabled = true,          action_tag = 1},
		{title = "Close Other Tabs",        is_separator = false, enabled = has_others,    action_tag = 2},
		{title = "Close Tabs to the Right", is_separator = false, enabled = has_right,     action_tag = 3},
		{title = "",                        is_separator = true,  enabled = false,         action_tag = 0},
		{title = "Split Pane Right",        binding = bind(app, path, .Pane_Split_Right), is_separator = false, enabled = true,          action_tag = 4},
		{title = "New Tab",                 binding = bind(app, path, .Tab_New),          is_separator = false, enabled = true,          action_tag = 5},
	}

	lx, ly := mx / app.window.pixel_ratio, my / app.window.pixel_ratio
	tag := plat_win.platform_show_context_menu(app.window.handle, lx, ly, items)
	_tab_menu_dispatch(app, tab_idx, tag)
}
