package term

// Group ("ruang") operations served over Term.app's control socket (app path).
// Part of Tier 3 Application Shell (src/app/term/*).
//
// Closing a group detaches its tabs; it never ends a session (A-I2).

import "core:fmt"
import "core:strings"

import ctrl_feat "../../features/control"
import tabs_feat "../../features/tabs"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import chrome_render "../../../packages/composer/chrome_gpu"

@(private = "file")
_Tab_Project :: struct {
	key:  string,
	name: string,
	ok:   bool,
}

// app_sync_tabs_group puts non-manual tabs sharing a project key (2+ tabs) into that project's
// auto group and drops auto groups left empty. Manual tabs keep their group and do not count
// toward an auto group. Reports whether any tab or group changed.
app_sync_tabs_group :: proc(app: ^Term_App) -> (changed: bool) {
	if app == nil do return false
	groups_before := len(app.tabs_mgr.groups)
	resolved := make([]_Tab_Project, len(app.tabs_mgr.entries), context.temp_allocator)
	counts := make(map[string]int, 0, context.temp_allocator)

	for &tab, i in app.tabs_mgr.entries {
		if tab.manual_group do continue
		key, name, ok := _resolve_tab_project(app, &tab)
		if !ok do continue
		resolved[i] = {key = key, name = name, ok = true}
		counts[key] += 1
	}

	for &tab, i in app.tabs_mgr.entries {
		if tab.manual_group do continue
		gid: u32
		if resolved[i].ok && counts[resolved[i].key] >= 2 {
			gid = _ensure_auto_group(app, resolved[i].key, resolved[i].name)
		}
		if gid != tab.group_id {
			tab.group_id = gid
			changed = true
		}
	}

	tabs_feat.tabs_manager_cleanup_empty_auto_groups(&app.tabs_mgr)
	if len(app.tabs_mgr.groups) != groups_before do changed = true
	if changed do tabs_feat.tabs_manager_reorder_group_adjacent(&app.tabs_mgr)
	return changed
}

// _resolve_tab_project resolves a tab's project key and name. Caches (cwd -> key, name)
// on Tab_Entry to avoid filesystem syscalls.
_resolve_tab_project :: proc(app: ^Term_App, tab: ^tabs_feat.Tab_Entry) -> (key: string, name: string, ok: bool) {
	pane_ids := make([dynamic]u32, context.temp_allocator)
	app_tab_pane_ids(tab, &pane_ids)
	if len(pane_ids) == 0 do return "", "", false
	p := mux_feat.multiplexer_get_pane(&app.mux, pane_ids[0])
	if p == nil || p.session == nil do return "", "", false

	scratch: [1024]u8
	cwd := sess_feat.session_get_current_cwd(p.session, scratch[:])
	if len(cwd) == 0 {
		tab.cwd_checked, tab.has_space, tab.cached_cwd_over_limit = false, false, false
		tab.cached_cwd_len, tab.cached_key_len, tab.cached_name_len = 0, 0, 0
		return "", "", false
	}
	if len(cwd) > len(tab.cached_cwd_buf) {
		tab.cwd_checked, tab.cached_cwd_over_limit, tab.has_space = true, true, false
		tab.cached_cwd_len, tab.cached_key_len, tab.cached_name_len = 0, 0, 0
		return "", "", false
	}
	cached_cwd := string(tab.cached_cwd_buf[:tab.cached_cwd_len])
	if !tab.cwd_checked || tab.cached_cwd_over_limit || cached_cwd != cwd {
		key_buf: [tabs_feat.GROUP_KEY_MAX]u8
		exists_proc := app.tabs_mgr.project_exists_proc
		realpath_proc := app.tabs_mgr.project_realpath_proc
		k, n, resolved_ok := tabs_feat.resolve_project_key_custom(cwd, key_buf[:], exists_proc, realpath_proc)
		tab.cwd_checked, tab.cached_cwd_over_limit, tab.has_space = true, false, resolved_ok
		tab.cached_cwd_len = copy(tab.cached_cwd_buf[:], cwd)
		tab.cached_key_len = copy(tab.cached_key_buf[:], k) if resolved_ok else 0
		tab.cached_name_len = copy(tab.cached_name_buf[:], n) if resolved_ok else 0
	}
	if !tab.has_space do return "", "", false
	return string(tab.cached_key_buf[:tab.cached_key_len]), string(tab.cached_name_buf[:tab.cached_name_len]), true
}

@(private = "file")
_ensure_auto_group :: proc(app: ^Term_App, key: string, name: string) -> u32 {
	if g := tabs_feat.tabs_manager_find_auto_group_by_key(&app.tabs_mgr, key); g != nil do return g.id
	gid, created := tabs_feat.tabs_manager_create_group(&app.tabs_mgr, _cut_utf8(name, tabs_feat.GROUP_NAME_MAX), .Auto, key)
	return gid if created else 0
}

// _cut_utf8 shortens s to at most max bytes without splitting a rune.
@(private = "file")
_cut_utf8 :: proc(s: string, max: int) -> string {
	if len(s) <= max do return s
	n := max
	for n > 0 && s[n] & 0xC0 == 0x80 do n -= 1
	return s[:n]
}

control_find_group :: proc(app: ^Term_App, gid: u32, name: string) -> ^tabs_feat.Tab_Group {
	if gid > 0 do return tabs_feat.tabs_manager_find_group(&app.tabs_mgr, gid)
	return tabs_feat.tabs_manager_find_group_by_name(&app.tabs_mgr, name)
}

// control_check_view accepts the view ids of this Term.app: view 1 (or no view).
control_check_view :: proc(view_id: u32, b: ^strings.Builder) -> bool {
	if view_id <= 1 do return true
	ctrl_feat.control_write_err(b, .Not_Found, "no such view")
	return false
}

control_op_group_new :: proc(app: ^Term_App, name: string, view_id: u32, principal: string, b: ^strings.Builder) -> bool {
	if !control_check_view(view_id, b) do return false
	g_name, key := name, ""
	if len(principal) > 0 {
		if control_guest_group(app, principal) != nil {
			ctrl_feat.control_write_err(b, .Busy, "this guest already has a group")
			return false
		}
		g_name, key = _cut_utf8(principal, tabs_feat.GROUP_NAME_MAX), principal
	} else if len(g_name) == 0 {
		g_name = fmt.tprintf("group-%d", app.tabs_mgr.next_group_id)
	}
	gid, ok := tabs_feat.tabs_manager_create_group(&app.tabs_mgr, g_name, .Named, key)
	if !ok {
		ctrl_feat.control_write_err(b, .Bad_Request, "group name must be 1-63 bytes")
		return false
	}
	chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
	ctrl_feat.control_write_ok(b)
	fmt.sbprintf(b, "%d\n", gid)
	return true
}

control_op_group_ls :: proc(app: ^Term_App, principal: string, as_json: bool, b: ^strings.Builder) -> bool {
	_ = app_sync_tabs_group(app)
	ctrl_feat.control_write_ok(b)
	if as_json do fmt.sbprintf(b, "[")
	else do fmt.sbprintf(b, "ID\tNAME\tORIGIN\tTABS\tSTATUS\n")
	row := 0
	for &g in app.tabs_mgr.groups {
		if len(principal) > 0 && (g.origin != .Named || tabs_feat.group_key(&g) != principal) do continue
		_group_ls_row(app, &g, row, len(principal) > 0, as_json, b)
		row += 1
	}
	if as_json do fmt.sbprintf(b, "]\n")
	return false
}

@(private = "file")
_group_ls_row :: proc(app: ^Term_App, g: ^tabs_feat.Tab_Group, index: int, guest, as_json: bool, b: ^strings.Builder) {
	cnt := tabs_feat.tabs_manager_tab_count_for_group(&app.tabs_mgr, g.id)
	st := tabs_feat.group_status_name(app_group_status(&app.tabs_mgr, &app.mux, g.id))
	origin := "auto" if g.origin == .Auto else ("guest" if guest else "named")
	if !as_json {
		fmt.sbprintf(b, "%d\t%s\t%s\t%d\t%s\n", g.id, tabs_feat.group_name(g), origin, cnt, st)
		return
	}
	if index > 0 do fmt.sbprintf(b, ",")
	fmt.sbprintf(b, "{{\"id\":%d,\"name\":%q,\"origin\":%q,\"tabs\":%d,\"status\":%q}}", g.id, tabs_feat.group_name(g), origin, cnt, st)
}

control_op_group_rename :: proc(app: ^Term_App, gid: u32, gname: string, new_name: string, principal: string, b: ^strings.Builder) -> bool {
	g := control_find_group(app, gid, gname)
	if g == nil {
		ctrl_feat.control_write_err(b, .Not_Found, "no such group")
		return false
	}
	if len(principal) > 0 {
		_, ok := control_guest_guard_group(app, principal, gid, gname, b)
		if !ok do return false
	}
	if !tabs_feat.tabs_manager_rename_group(&app.tabs_mgr, g.id, new_name) {
		ctrl_feat.control_write_err(b, .Bad_Request, "group name must be 1-63 bytes")
		return false
	}
	chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
	ctrl_feat.control_write_ok(b)
	return true
}

control_op_group_close :: proc(app: ^Term_App, gid: u32, gname: string, principal: string, b: ^strings.Builder) -> bool {
	g := control_find_group(app, gid, gname)
	if g == nil {
		ctrl_feat.control_write_err(b, .Not_Found, "no such group")
		return false
	}
	if len(principal) > 0 {
		_, ok := control_guest_guard_group(app, principal, gid, gname, b)
		if !ok do return false
	}
	target := g.id
	tab_ids := make([dynamic]u32, 0, len(app.tabs_mgr.entries), context.temp_allocator)
	for &tab in app.tabs_mgr.entries {
		if tab.group_id == target do append(&tab_ids, tab.id)
	}
	for tid in tab_ids {
		for &tab, i in app.tabs_mgr.entries {
			if tab.id == tid {
				control_detach_tab(app, i)
				break
			}
		}
	}
	_ = tabs_feat.tabs_manager_remove_group(&app.tabs_mgr, target)
	tabs_feat.tabs_manager_reorder_group_adjacent(&app.tabs_mgr)
	chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
	ctrl_feat.control_write_ok(b)
	return true
}

// control_tab_index finds a tab by id; ids are stable across reorders.
@(private = "file")
control_tab_index :: proc(app: ^Term_App, tab_id: u32, b: ^strings.Builder) -> (idx: int, ok: bool) {
	for &tab, i in app.tabs_mgr.entries {
		if tab.id == tab_id do return i, true
	}
	ctrl_feat.control_write_err(b, .Not_Found, "no such tab")
	return -1, false
}

control_op_tab_move_group :: proc(app: ^Term_App, tab_id: u32, gid: u32, gname, principal: string, b: ^strings.Builder) -> bool {
	if len(principal) > 0 {
		if !control_guest_tab_in_group(app, principal, tab_id, b) do return false
		if _, ok := control_guest_guard_group(app, principal, gid, gname, b); !ok do return false
	}
	if _, ok := control_tab_index(app, tab_id, b); !ok do return false
	g := control_find_group(app, gid, gname)
	if g == nil {
		ctrl_feat.control_write_err(b, .Not_Found, "no such group")
		return false
	}
	return _tab_assign_group(app, tab_id, g.id, b)
}

control_op_tab_ungroup :: proc(app: ^Term_App, tab_id: u32, principal: string, b: ^strings.Builder) -> bool {
	if len(principal) > 0 {
		ctrl_feat.control_write_err(b, .Forbidden, CONTROL_GUEST_FORBIDDEN)
		return false
	}
	if _, ok := control_tab_index(app, tab_id, b); !ok do return false
	return _tab_assign_group(app, tab_id, 0, b)
}

// _tab_assign_group is a manual move: auto-grouping leaves the tab where a person put it.
@(private = "file")
_tab_assign_group :: proc(app: ^Term_App, tab_id: u32, gid: u32, b: ^strings.Builder) -> bool {
	_ = tabs_feat.tabs_manager_assign_tab_group(&app.tabs_mgr, tab_id, gid, true)
	tabs_feat.tabs_manager_cleanup_empty_auto_groups(&app.tabs_mgr)
	tabs_feat.tabs_manager_reorder_group_adjacent(&app.tabs_mgr)
	chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
	ctrl_feat.control_write_ok(b)
	return true
}
