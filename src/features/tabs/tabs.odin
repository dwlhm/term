package feature_tabs

import "base:runtime"
import comp "../../../packages/ui/components"
import chrome_splits "../../../packages/ui/splits"

Tab_Entry :: struct {
	id:               u32,
	title_buf:        [128]u8,
	title_len:        int,
	custom_title:     bool,
	split_tree:       ^chrome_splits.Split_Node,
	active_pane_id:   u32,
	group_id:         u32,
	manual_group:          bool,
	cwd_checked:           bool,
	has_space:             bool,
	cached_cwd_over_limit: bool,
	cached_cwd_buf:        [1024]u8,
	cached_cwd_len:        int,
	cached_key_buf:        [GROUP_KEY_MAX + 1]u8,
	cached_key_len:        int,
	cached_name_buf:       [GROUP_NAME_MAX + 1]u8,
	cached_name_len:       int,
}

Tabs_Manager :: struct {
	entries:              [dynamic]Tab_Entry,
	groups:               [dynamic]Tab_Group,
	active_idx:           int,
	bar_rect:             [4]f32,
	next_tab_id:          u32,
	next_group_id:        u32,
	allocator:            runtime.Allocator,
	project_exists_proc:   Path_Exists_Proc,
	project_realpath_proc: Path_Realpath_Proc,
}

@(private = "file")
_copy_title :: proc(entry: ^Tab_Entry, title: string) {
	copy_len := min(len(title), len(entry.title_buf) - 1)
	copy(entry.title_buf[:copy_len], title[:copy_len])
	entry.title_len = copy_len
}

@(private = "file")
_adjust_active_after_remove :: proc(tm: ^Tabs_Manager, removed_idx: int) {
	if len(tm.entries) == 0 {
		tm.active_idx = -1
		return
	}
	if tm.active_idx > removed_idx {
		tm.active_idx -= 1
	} else if tm.active_idx >= len(tm.entries) {
		tm.active_idx = len(tm.entries) - 1
	}
}

tabs_manager_init :: proc(tm: ^Tabs_Manager, bar_rect: [4]f32, allocator := context.allocator) {
	if tm == nil do return
	tm.allocator = allocator
	tm.bar_rect = bar_rect
	tm.active_idx = -1
	tm.next_tab_id = 1
	tm.next_group_id = 1
	tm.entries = make([dynamic]Tab_Entry, allocator)
	tm.groups = make([dynamic]Tab_Group, allocator)
	tm.project_exists_proc = os_exists_proc
	tm.project_realpath_proc = os_realpath_proc
}

tabs_manager_destroy :: proc(tm: ^Tabs_Manager) {
	if tm == nil do return
	for &entry in tm.entries {
		if entry.split_tree != nil {
			chrome_splits.split_tree_destroy(entry.split_tree, tm.allocator)
			entry.split_tree = nil
		}
	}
	delete(tm.entries)
	delete(tm.groups)
	tm.entries = nil
	tm.groups = nil
	tm.active_idx = -1
	tm.next_group_id = 1
}

tabs_manager_create_tab :: proc(tm: ^Tabs_Manager, title: string, initial_pane_id: u32) -> (tab_id: u32, tab_idx: int) {
	if tm == nil do return 0, -1

	tab_id = tm.next_tab_id
	tm.next_tab_id += 1

	entry := Tab_Entry{
		id             = tab_id,
		active_pane_id = initial_pane_id,
		split_tree     = chrome_splits.split_node_create_leaf(initial_pane_id, tm.allocator),
	}
	_copy_title(&entry, title)

	tab_idx = len(tm.entries)
	append(&tm.entries, entry)
	if tm.active_idx < 0 || tm.active_idx >= len(tm.entries) {
		tm.active_idx = tab_idx
	}
	return tab_id, tab_idx
}

tabs_manager_close_tab :: proc(tm: ^Tabs_Manager, tab_idx: int) -> bool {
	if tm == nil || tab_idx < 0 || tab_idx >= len(tm.entries) do return false

	if tm.entries[tab_idx].split_tree != nil {
		chrome_splits.split_tree_destroy(tm.entries[tab_idx].split_tree, tm.allocator)
		tm.entries[tab_idx].split_tree = nil
	}
	ordered_remove(&tm.entries, tab_idx)
	_adjust_active_after_remove(tm, tab_idx)
	return true
}

tabs_manager_detach_tab_tree :: proc(tm: ^Tabs_Manager, tab_idx: int) -> (tree: ^chrome_splits.Split_Node, active_pane_id: u32, ok: bool) {
	if tm == nil || tab_idx < 0 || tab_idx >= len(tm.entries) do return nil, 0, false

	tree = tm.entries[tab_idx].split_tree
	active_pane_id = tm.entries[tab_idx].active_pane_id
	tm.entries[tab_idx].split_tree = nil

	ordered_remove(&tm.entries, tab_idx)
	_adjust_active_after_remove(tm, tab_idx)
	return tree, active_pane_id, true
}

tabs_manager_select_tab :: proc(tm: ^Tabs_Manager, tab_idx: int) -> bool {
	if tm == nil || tab_idx < 0 || tab_idx >= len(tm.entries) do return false
	tm.active_idx = tab_idx
	entry := &tm.entries[tab_idx]
	if entry.group_id > 0 {
		if g := tabs_manager_find_group(tm, entry.group_id); g != nil {
			g.last_active_tab_id = entry.id
		}
	}
	return true
}

tabs_manager_move_tab :: proc(tm: ^Tabs_Manager, from_idx, to_idx: int) -> bool {
	if tm == nil || from_idx < 0 || from_idx >= len(tm.entries) || to_idx < 0 || to_idx >= len(tm.entries) do return false
	if from_idx == to_idx do return true

	entry := tm.entries[from_idx]
	ordered_remove(&tm.entries, from_idx)
	inject_at(&tm.entries, to_idx, entry)

	if tm.active_idx == from_idx {
		tm.active_idx = to_idx
	} else if from_idx < tm.active_idx && to_idx >= tm.active_idx {
		tm.active_idx -= 1
	} else if from_idx > tm.active_idx && to_idx <= tm.active_idx {
		tm.active_idx += 1
	}
	return true
}

tabs_manager_get_active :: proc(tm: ^Tabs_Manager) -> (tab_idx: int, entry: ^Tab_Entry) {
	if tm == nil || tm.active_idx < 0 || tm.active_idx >= len(tm.entries) {
		return -1, nil
	}
	return tm.active_idx, &tm.entries[tm.active_idx]
}

tabs_manager_set_title :: proc(tm: ^Tabs_Manager, tab_idx: int, title: string, force: bool = false) -> bool {
	if tm == nil || tab_idx < 0 || tab_idx >= len(tm.entries) do return false

	entry := &tm.entries[tab_idx]
	if entry.custom_title && !force do return false
	_copy_title(entry, title)
	return true
}

tabs_manager_set_custom_title :: proc(tm: ^Tabs_Manager, tab_idx: int, title: string) -> bool {
	if tm == nil || tab_idx < 0 || tab_idx >= len(tm.entries) do return false

	entry := &tm.entries[tab_idx]
	if len(title) > 0 {
		entry.custom_title = true
		_copy_title(entry, title)
	} else {
		entry.custom_title = false
	}
	return true
}

tabs_manager_tab_count :: proc(tm: ^Tabs_Manager) -> int {
	if tm == nil do return 0
	return len(tm.entries)
}

tabs_manager_update_layout :: proc(tm: ^Tabs_Manager, content_rect: [4]f32) {
	if tm == nil do return
	_, active_entry := tabs_manager_get_active(tm)
	if active_entry != nil && active_entry.split_tree != nil {
		chrome_splits.split_tree_layout(active_entry.split_tree, content_rect)
	}
}

tabs_manager_tab_bar_props :: proc(
	tm: ^Tabs_Manager,
	items_buf: ^[comp.MAX_RESOLVED_TABS]comp.Tab_Item_Props,
) -> (props: comp.Tab_Bar_Props, ok: bool) {
	if tm == nil || items_buf == nil || tm.bar_rect[2] <= 0 || tm.bar_rect[3] <= 0 do return {}, false

	count := min(len(tm.entries), comp.MAX_RESOLVED_TABS)
	for i in 0..<count {
		e := &tm.entries[i]
		items_buf[i] = comp.Tab_Item_Props{
			id     = e.id,
			title  = string(e.title_buf[:e.title_len]) if e.title_len > 0 else "Shell",
			active = (i == tm.active_idx),
		}
	}
	return comp.Tab_Bar_Props{
		screen_w      = tm.bar_rect[2],
		bar_h         = tm.bar_rect[3],
		offset_y      = tm.bar_rect[1],
		alpha         = 1.0,
		scale         = 1.0,
		interactive   = true,
		is_fullscreen = true,
		tabs          = items_buf[:count],
	}, true
}
