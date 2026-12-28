package feature_tabs

// Tab groups ("ruang"): a tab belongs to at most one group. Pure model, no I/O.
// Part of Tier 3 Application Shell (src/features/tabs).

Group_Origin :: enum u8 {
	Auto,
	Named,
}

// Group_Status is what a group shows: the highest status among its tabs.
Group_Status :: enum u8 {
	Idle,
	Done,
	Running,
	Waiting,
	Failed,
}

// Pane_Facts is what one pane's session reports now.
Pane_Facts :: struct {
	alive:         bool,
	exit_code:     int,
	program_error: bool,
	blocked:       bool,
	notified:      bool,
	running:       bool,
	done:          bool,
}

GROUP_NAME_MAX :: 63
GROUP_KEY_MAX  :: 255

Tab_Group :: struct {
	id:                 u32,
	name_buf:           [GROUP_NAME_MAX + 1]u8,
	name_len:           int,
	key_buf:            [GROUP_KEY_MAX + 1]u8,
	key_len:            int,
	color:              [4]f32,
	color_index:        u8,
	origin:             Group_Origin,
	last_active_tab_id: u32,
}

group_name :: proc "contextless" (g: ^Tab_Group) -> string {
	if g == nil do return ""
	return string(g.name_buf[:g.name_len])
}

group_key :: proc "contextless" (g: ^Tab_Group) -> string {
	if g == nil do return ""
	return string(g.key_buf[:g.key_len])
}

group_status_of :: proc "contextless" (f: Pane_Facts) -> Group_Status {
	if (!f.alive && f.exit_code != 0) || f.program_error do return .Failed
	if f.blocked || f.notified do return .Waiting
	if f.running do return .Running
	if f.done do return .Done
	return .Idle
}

group_status_join :: proc "contextless" (a, b: Group_Status) -> Group_Status {
	return a if a > b else b
}

group_status_name :: proc "contextless" (s: Group_Status) -> string {
	switch s {
	case .Idle:    return "idle"
	case .Done:    return "done"
	case .Running: return "running"
	case .Waiting: return "waiting"
	case .Failed:  return "failed"
	}
	return "idle"
}

// tabs_manager_create_group fails on an empty or over-long name or key; nothing is truncated.
tabs_manager_create_group :: proc(tm: ^Tabs_Manager, name: string, origin: Group_Origin, key: string = "") -> (group_id: u32, ok: bool) {
	if tm == nil || len(name) == 0 || len(name) > GROUP_NAME_MAX || len(key) > GROUP_KEY_MAX do return 0, false
	group_id = tm.next_group_id
	tm.next_group_id += 1

	g := Tab_Group{id = group_id, origin = origin}
	g.name_len = copy(g.name_buf[:], name)
	g.key_len = copy(g.key_buf[:], key)
	idx := group_color_index_from_key(key if len(key) > 0 else name)
	g.color_index = u8(idx)
	g.color = group_color_at(idx)
	append(&tm.groups, g)
	return group_id, true
}

tabs_manager_find_group :: proc(tm: ^Tabs_Manager, id: u32) -> ^Tab_Group {
	if tm == nil || id == 0 do return nil
	for &g in tm.groups {
		if g.id == id do return &g
	}
	return nil
}

tabs_manager_find_group_by_name :: proc(tm: ^Tabs_Manager, name: string) -> ^Tab_Group {
	if tm == nil || len(name) == 0 do return nil
	for &g in tm.groups {
		if group_name(&g) == name do return &g
	}
	return nil
}

tabs_manager_find_auto_group_by_key :: proc(tm: ^Tabs_Manager, key: string) -> ^Tab_Group {
	if tm == nil || len(key) == 0 do return nil
	for &g in tm.groups {
		if g.origin == .Auto && group_key(&g) == key do return &g
	}
	return nil
}

// tabs_manager_rename_group keeps the origin: a renamed auto group stays auto.
tabs_manager_rename_group :: proc(tm: ^Tabs_Manager, id: u32, new_name: string) -> bool {
	g := tabs_manager_find_group(tm, id)
	if g == nil || len(new_name) == 0 || len(new_name) > GROUP_NAME_MAX do return false
	g.name_len = copy(g.name_buf[:], new_name)
	return true
}

// tabs_manager_set_group_color picks a colour of the palette, see group_color_at.
tabs_manager_set_group_color :: proc(tm: ^Tabs_Manager, id: u32, color_index: int) -> bool {
	g := tabs_manager_find_group(tm, id)
	if g == nil || color_index < 0 || color_index >= GROUP_COLOR_COUNT do return false
	g.color_index = u8(color_index)
	g.color = group_color_at(color_index)
	return true
}

// tabs_manager_refresh_group_colors updates each group's RGBA color from the
// active theme palette after a Dark/Light mode change.
tabs_manager_refresh_group_colors :: proc(tm: ^Tabs_Manager) {
	if tm == nil do return
	for &g in tm.groups {
		idx := int(g.color_index) % GROUP_COLOR_COUNT
		g.color = group_color_at(idx)
	}
}

// tabs_manager_group_use_order: that of its most recently shown tab, 0 = none was shown.
tabs_manager_group_use_order :: proc(tm: ^Tabs_Manager, group_id: u32) -> (order: u64) {
	if tm == nil || group_id == 0 do return 0
	for &tab, i in tm.entries do if tab.group_id == group_id do order = max(order, tabs_manager_use_order(tm, i))
	return order
}

tabs_manager_move_group :: proc(tm: ^Tabs_Manager, from_idx, to_idx: int) -> bool {
	if tm == nil || from_idx < 0 || from_idx >= len(tm.groups) || to_idx < 0 || to_idx >= len(tm.groups) do return false
	if from_idx == to_idx do return true
	group := tm.groups[from_idx]
	ordered_remove(&tm.groups, from_idx)
	inject_at(&tm.groups, to_idx, group)
	return true
}

// tabs_manager_place_group puts a group, with its tabs, right before or after another one.
tabs_manager_place_group :: proc(tm: ^Tabs_Manager, group_id, beside_id: u32, after: bool) -> bool {
	index_of :: proc(tm: ^Tabs_Manager, id: u32) -> int {
		for &g, i in tm.groups do if g.id == id do return i
		return -1
	}
	if tm == nil || group_id == beside_id || index_of(tm, group_id) < 0 || index_of(tm, beside_id) < 0 do return false
	tabs_manager_arrange(tm)
	from := index_of(tm, group_id)
	_ = tabs_manager_move_group(tm, from, _index_beside(from, index_of(tm, beside_id), after))
	tabs_manager_reorder_group_adjacent(tm)
	return true
}

// tabs_manager_ungroup removes a group and keeps its tabs. A person chose it, so auto-grouping
// does not group them again.
tabs_manager_ungroup :: proc(tm: ^Tabs_Manager, id: u32) -> bool {
	if tabs_manager_find_group(tm, id) == nil do return false
	for &tab in tm.entries {
		if tab.group_id != id do continue
		tab.group_id = 0
		tab.manual_group = true
	}
	_ = tabs_manager_remove_group(tm, id)
	tabs_manager_reorder_group_adjacent(tm)
	return true
}

tabs_manager_remove_group :: proc(tm: ^Tabs_Manager, id: u32) -> bool {
	if tm == nil || id == 0 do return false
	for &g, i in tm.groups {
		if g.id == id {
			ordered_remove(&tm.groups, i)
			return true
		}
	}
	return false
}

tabs_manager_tab_count_for_group :: proc(tm: ^Tabs_Manager, group_id: u32) -> int {
	if tm == nil || group_id == 0 do return 0
	count := 0
	for &tab in tm.entries {
		if tab.group_id == group_id do count += 1
	}
	return count
}

// tabs_manager_cleanup_empty_auto_groups drops auto groups that hold no tab; named groups stay until closed.
tabs_manager_cleanup_empty_auto_groups :: proc(tm: ^Tabs_Manager) {
	if tm == nil do return
	for i := len(tm.groups) - 1; i >= 0; i -= 1 {
		g := &tm.groups[i]
		if g.origin == .Auto && tabs_manager_tab_count_for_group(tm, g.id) == 0 {
			ordered_remove(&tm.groups, i)
		}
	}
}

// tabs_manager_assign_tab_group sets the one group of a tab (0 = none). manual = a person chose it,
// so auto-grouping leaves the tab alone.
tabs_manager_assign_tab_group :: proc(tm: ^Tabs_Manager, tab_id: u32, group_id: u32, manual: bool) -> bool {
	if tm == nil || tab_id == 0 do return false
	if group_id > 0 && tabs_manager_find_group(tm, group_id) == nil do return false
	for &tab in tm.entries {
		if tab.id != tab_id do continue
		tab.group_id = group_id
		if manual do tab.manual_group = true
		if g := tabs_manager_find_group(tm, group_id); g != nil do g.last_active_tab_id = tab_id
		return true
	}
	return false
}

// tabs_manager_reorder_group_adjacent lists the tabs group by group, then the ungrouped ones.
// Every tab appears exactly once; a tab whose group is gone becomes ungrouped.
tabs_manager_reorder_group_adjacent :: proc(tm: ^Tabs_Manager) {
	if tm == nil || len(tm.entries) <= 1 do return
	act_id := tabs_manager_active_tab_id(tm)
	new_entries := make([dynamic]Tab_Entry, 0, len(tm.entries), tm.allocator)
	for &g in tm.groups {
		for tab in tm.entries do if tab.group_id == g.id do append(&new_entries, tab)
	}
	for tab in tm.entries {
		if tabs_manager_find_group(tm, tab.group_id) != nil do continue
		entry := tab
		entry.group_id = 0
		append(&new_entries, entry)
	}
	delete(tm.entries)
	tm.entries = new_entries
	tm.active_idx = 0 if len(tm.entries) > 0 else -1
	for tab, i in tm.entries {
		if tab.id == act_id do tm.active_idx = i
	}
}

@(private = "file")
tabs_manager_active_tab_id :: proc(tm: ^Tabs_Manager) -> u32 {
	if tm.active_idx < 0 || tm.active_idx >= len(tm.entries) do return 0
	return tm.entries[tm.active_idx].id
}
