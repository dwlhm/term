package term

// Tab Actions & Tab Context Menu Handlers
// Part of Tier 3 Application Shell (src/app/term/*).

import "core:c"
import "core:fmt"
import "core:strings"
import "vendor:sdl3"
import keymap "../../../packages/keymap"
import plat_win "../../platform/window"
import chrome_splits "../../../packages/splits"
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

// app_duplicate_tab opens a shell in the folder and the group of a tab, and shows it. Without a
// new session the tab that was shown stays.
app_duplicate_tab :: proc(app: ^Term_App, tab_idx: int) -> bool {
	if app == nil || tab_idx < 0 || tab_idx >= len(app.tabs_mgr.entries) do return false
	shown_id: u32 // selecting a tab can reorder them
	if _, shown := tabs_feat.tabs_manager_get_active(&app.tabs_mgr); shown != nil do shown_id = shown.id
	group_id, manual := app.tabs_mgr.entries[tab_idx].group_id, app.tabs_mgr.entries[tab_idx].manual_group
	app_select_tab(app, tab_idx) // the new shell starts in the folder of the focused pane
	new_p, ok := app_spawn_terminal_pane(app, 24, 80)
	if !ok {
		app_select_tab(app, tabs_feat.tabs_manager_tab_index(&app.tabs_mgr, shown_id))
		return false
	}
	title := app_pane_title(app, new_p, "Shell")
	new_id, new_idx := tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, title, new_p)
	if group_id != 0 do _ = tabs_feat.tabs_manager_assign_tab_group(&app.tabs_mgr, new_id, group_id, manual)
	app_select_tab(app, new_idx)
	return true
}

@(private = "file")
_app_tab_move_to_new_window :: proc(app: ^Term_App, tab_idx: int) {
	if app == nil || tab_idx < 0 || tab_idx >= len(app.tabs_mgr.entries) || app_tab_hand_off_blocked(app, tab_idx) do return
	p := mux_feat.multiplexer_get_pane(&app.mux, app_tab_tiled_pane(app, &app.tabs_mgr.entries[tab_idx]))
	sess_id: u32
	peer: string
	if p != nil && p.session != nil {
		from: string
		sess_id, from = client_feat.client_set_session(&app.clients, p.session)
		peer = strings.clone(from, context.temp_allocator)
	}
	extra_pos: [2]string
	extra: []string
	if app.window.handle != nil {
		wx, wy: c.int
		if sdl3.GetWindowPosition(app.window.handle, &wx, &wy) {
			extra_pos = {"--pos", fmt.tprintf("%d,%d", int(wx) + 28, int(wy) + 28)}
			extra = extra_pos[:]
		}
	}
	if !rt.spawn_self(app_attach_window_args(sess_id, peer, ..extra), "") do return
	if len(app.tabs_mgr.entries) > 1 {
		_, _ = app_hand_off_tab_session(app, tab_idx)
		app_request_close_tabs(app, tab_idx)
	}
}

// app_hand_off_tab_session: the id of the tab's active session and the peer
// it lives on ("" = this machine), which a new window is about to show. With
// other tabs left, this window lets go of it (it keeps running, never
// killed); the last tab keeps showing it too. peer is a copy (temp).
app_hand_off_tab_session :: proc(app: ^Term_App, tab_idx: int) -> (id: u32, peer: string) {
	p := mux_feat.multiplexer_get_pane(&app.mux, app_tab_tiled_pane(app, &app.tabs_mgr.entries[tab_idx]))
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
		pane_id = app_tab_tiled_pane(app, entry)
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
	app_mark_chrome_dirty(app)
}

// app_new_tab_in_group spawns a shell tab assigned to group_id (0 = General/ungrouped)
// and selects it.
app_new_tab_in_group :: proc(app: ^Term_App, group_id: u32) -> bool {
	if app == nil do return false
	new_p, ok := app_spawn_terminal_pane(app, 24, 80)
	if !ok do return false
	title := app_pane_title(app, new_p, "Shell")
	new_id, new_idx := tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, title, new_p)
	if group_id != 0 do _ = tabs_feat.tabs_manager_assign_tab_group(&app.tabs_mgr, new_id, group_id, true)
	if new_idx >= 0 do app_select_tab(app, new_idx)
	return new_idx >= 0
}

// app_new_tab_in_active_group opens a new tab in the currently selected group (or General),
// keeping Cmd+T and the Tab Strip "+" button 100% consistent.
app_new_tab_in_active_group :: proc(app: ^Term_App) {
	if app == nil do return
	active_gid: u32 = 0
	if _, act := tabs_feat.tabs_manager_get_active(&app.tabs_mgr); act != nil do active_gid = act.group_id
	_ = app_new_tab_in_group(app, active_gid)
}

// app_next_group_name returns the next unused "Group N" name into buf.
app_next_group_name :: proc(tm: ^tabs_feat.Tabs_Manager, buf: []u8) -> string {
	for n := 1; n <= 999; n += 1 {
		name := fmt.bprintf(buf, "Group %d", n)
		if tabs_feat.tabs_manager_find_group_by_name(tm, name) == nil do return name
	}
	return "Group"
}

// app_create_new_group_and_select creates a new named group, spawns an initial tab inside it,
// and switches directly to that group.
app_create_new_group_and_select :: proc(app: ^Term_App) -> u32 {
	if app == nil do return 0
	name_buf: [32]u8
	name := app_next_group_name(&app.tabs_mgr, name_buf[:])
	gid, ok := tabs_feat.tabs_manager_create_group(&app.tabs_mgr, name, .Named)
	if !ok do return 0
	if !app_new_tab_in_group(app, gid) {
		_ = tabs_feat.tabs_manager_remove_group(&app.tabs_mgr, gid)
		return 0
	}
	return gid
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
	case 7: _ = app_duplicate_tab(app, tab_idx)
	case 8: _app_tab_move_to_new_window(app, tab_idx)
	case 9: _app_tab_move_pane_to_new_tab(app, tab_idx)
	case 10:
		if tab_idx >= 0 && tab_idx < len(app.tabs_mgr.entries) {
			name_buf: [32]u8
			name := app_next_group_name(&app.tabs_mgr, name_buf[:])
			if gid, ok := tabs_feat.tabs_manager_create_group(&app.tabs_mgr, name, .Named); ok {
				_ = app_move_tab_to_group(app, app.tabs_mgr.entries[tab_idx].id, gid)
			}
		}
	case 11:
		if tab_idx >= 0 && tab_idx < len(app.tabs_mgr.entries) {
			_ = app_move_tab_to_group(app, app.tabs_mgr.entries[tab_idx].id, 0)
		}
	case:
		if tag >= 100 && tab_idx >= 0 && tab_idx < len(app.tabs_mgr.entries) {
			gid := u32(tag - 100)
			if tabs_feat.tabs_manager_find_group(&app.tabs_mgr, gid) != nil {
				_ = app_move_tab_to_group(app, app.tabs_mgr.entries[tab_idx].id, gid)
			}
		}
	}
}

// app_show_group_context_menu shows the native menu for a named group pill (right click in Pill 1).
app_show_group_context_menu :: proc(app: ^Term_App, group_id: u32, mx, my: f32) {
	if app == nil || group_id == 0 || tabs_feat.tabs_manager_find_group(&app.tabs_mgr, group_id) == nil do return
	items := []plat_win.Platform_Menu_Item{
		{title = "New Tab in Group", is_separator = false, enabled = true, action_tag = 1},
		{title = "Rename Group…",    is_separator = false, enabled = true, action_tag = 2},
		{title = "",                 is_separator = true,  enabled = false, action_tag = 0},
		{title = "Ungroup Tabs",     is_separator = false, enabled = true, action_tag = 3},
		{title = "Close Group",      is_separator = false, enabled = true, action_tag = 4},
	}
	lx, ly := mx / app.window.pixel_ratio, my / app.window.pixel_ratio
	tag := plat_win.platform_show_context_menu(app.window.handle, lx, ly, items)
	switch tag {
	case 1:
		_ = app_new_tab_in_group(app, group_id)
		overview_close(&app.overview)
	case 2:
		was_open := overview_is_open(&app.overview)
		if !was_open {
			app_overview_toggle(app, {level = .Groups})
		} else {
			app.overview.depth = 1
			app.overview.stack[0] = {level = .Groups}
			app.overview.stale = true
		}
		app.overview.close_after_rename = !was_open
		overview_rename_begin(app, {kind = .Group, group_id = group_id})
	case 3:
		for &t in app.tabs_mgr.entries {
			if t.group_id == group_id do t.group_id = 0
		}
		_ = tabs_feat.tabs_manager_remove_group(&app.tabs_mgr, group_id)
		app_mark_chrome_dirty(app)
	case 4:
		app_request_close_group(app, group_id)
	}
}

// app_show_tab_context_menu shows the native menu for a tab (right click on a tab pill).
app_show_tab_context_menu :: proc(app: ^Term_App, tab_idx: int, mx, my: f32) {
	if app == nil || tab_idx < 0 || tab_idx >= len(app.tabs_mgr.entries) do return

	tab_count := len(app.tabs_mgr.entries)
	has_others, has_right := tab_count > 1, tab_idx < tab_count - 1
	entry := &app.tabs_mgr.entries[tab_idx]
	can_move_pane := entry.split_tree != nil && entry.split_tree.kind != .Leaf
	can_move_tab := !app_tab_hand_off_blocked(app, tab_idx)
	in_group := entry.group_id != 0

	path_buf: [3]keymap.Scope
	path := term_focus_path(term_focused_in_alt_screen(&app.mux), &path_buf)
	bind := proc(app: ^Term_App, path: []keymap.Scope, act: Action_Id) -> keymap.Sequence {
		seq, _ := term_action_first_binding(&app.km, act, path)
		return seq
	}

	items := make([dynamic]plat_win.Platform_Menu_Item, 0, 24, context.temp_allocator)
	append(&items,
		plat_win.Platform_Menu_Item{title = "Duplicate Tab",           is_separator = false, enabled = true,          action_tag = 7},
		plat_win.Platform_Menu_Item{title = "Move Tab to New Group",   is_separator = false, enabled = true,          action_tag = 10},
		plat_win.Platform_Menu_Item{title = "Move Tab to General",     is_separator = false, enabled = in_group,      action_tag = 11},
	)
	added_groups := 0
	for &g in app.tabs_mgr.groups {
		if g.id == entry.group_id || added_groups >= 8 do continue
		lbl := fmt.tprintf("Move to %s", tabs_feat.group_name(&g))
		append(&items, plat_win.Platform_Menu_Item{title = lbl, is_separator = false, enabled = true, action_tag = 100 + int(g.id)})
		added_groups += 1
	}
	ref := session_ref_menu_ref(session_ref_of(&app.clients, tab_session(&app.mux, entry)))
	copy_items := session_ref_menu_items(ref)
	append(&items, plat_win.Platform_Menu_Item{is_separator = true})
	append(&items, ..copy_items[:])
	append(&items,
		plat_win.Platform_Menu_Item{title = "",                        is_separator = true,  enabled = false,         action_tag = 0},
		plat_win.Platform_Menu_Item{title = "Move Tab to New Window", is_separator = false, enabled = can_move_tab,  action_tag = 8},
		plat_win.Platform_Menu_Item{title = "Move Pane to New Tab",    is_separator = false, enabled = can_move_pane, action_tag = 9},
		plat_win.Platform_Menu_Item{title = "",                        is_separator = true,  enabled = false,         action_tag = 0},
		plat_win.Platform_Menu_Item{title = "Close Tab",               binding = bind(app, path, .Tab_Close),        is_separator = false, enabled = true,          action_tag = 1},
		plat_win.Platform_Menu_Item{title = "Close Other Tabs",        is_separator = false, enabled = has_others,    action_tag = 2},
		plat_win.Platform_Menu_Item{title = "Close Tabs to the Right", is_separator = false, enabled = has_right,     action_tag = 3},
		plat_win.Platform_Menu_Item{title = "",                        is_separator = true,  enabled = false,         action_tag = 0},
		plat_win.Platform_Menu_Item{title = "Split Pane Right",        binding = bind(app, path, .Pane_Split_Right), is_separator = false, enabled = true,          action_tag = 4},
		plat_win.Platform_Menu_Item{title = "New Tab",                 binding = bind(app, path, .Tab_New),          is_separator = false, enabled = true,          action_tag = 5},
	)

	lx, ly := mx / app.window.pixel_ratio, my / app.window.pixel_ratio
	tag := plat_win.platform_show_context_menu(app.window.handle, lx, ly, items[:])
	if app_session_ref_menu_dispatch(app, ref, tag) do return
	_tab_menu_dispatch(app, tab_idx, tag)
}
