package feature_tabs

import "base:runtime"
import "core:fmt"
import chrome_splits "../../../packages/splits"

TAB_TITLE_FALLBACK :: "Shell"
TAB_TITLE_MAX :: 127 // bytes; a longer title is cut

Tab_Entry :: struct {
	id:               u32,
	title_buf:        [TAB_TITLE_MAX + 1]u8,
	title_len:        int,
	custom_title:     bool,
	split_tree:       ^chrome_splits.Split_Node,
	active_pane_id:   u32,
	group_id:         u32,
	last_used:        u64, // Tabs_Manager.use_count when the tab was last shown; 0 = never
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
	next_tab_id:          u32,
	next_group_id:        u32,
	use_count:            u64,
	arranged:             bool, // a person ordered tabs or groups: lists show them as stored, not by last use
	allocator:           runtime.Allocator,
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

tabs_manager_init :: proc(tm: ^Tabs_Manager, allocator := context.allocator) {
	if tm == nil do return
	tm.allocator = allocator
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

@(private = "file")
_mark_used :: proc(tm: ^Tabs_Manager, entry: ^Tab_Entry) {
	tm.use_count += 1
	entry.last_used = tm.use_count
}

// tabs_manager_use_order: higher means shown more recently. The active tab is in use now, also
// when it became active without being selected (its neighbour was closed).
tabs_manager_use_order :: proc(tm: ^Tabs_Manager, tab_idx: int) -> u64 {
	if tm == nil || tab_idx < 0 || tab_idx >= len(tm.entries) do return 0
	return max(u64) if tab_idx == tm.active_idx else tm.entries[tab_idx].last_used
}

tabs_manager_select_tab :: proc(tm: ^Tabs_Manager, tab_idx: int) -> bool {
	if tm == nil || tab_idx < 0 || tab_idx >= len(tm.entries) do return false
	if _, left := tabs_manager_get_active(tm); left != nil do _mark_used(tm, left)
	tm.active_idx = tab_idx
	entry := &tm.entries[tab_idx]
	_mark_used(tm, entry)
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

// tabs_manager_arrange stores the order that lists show until then, most recently used first,
// so that a person can change it. Groups come before the tabs in none, as always in entries.
tabs_manager_arrange :: proc(tm: ^Tabs_Manager) {
	if tm == nil || tm.arranged do return
	for i in 1 ..< len(tm.entries) {
		to := i
		for to > 0 && tabs_manager_use_order(tm, to - 1) < tabs_manager_use_order(tm, i) do to -= 1
		_ = tabs_manager_move_tab(tm, i, to)
	}
	for i in 1 ..< len(tm.groups) {
		to := i
		for to > 0 && tabs_manager_group_use_order(tm, tm.groups[to - 1].id) < tabs_manager_group_use_order(tm, tm.groups[i].id) do to -= 1
		_ = tabs_manager_move_group(tm, i, to)
	}
	tabs_manager_reorder_group_adjacent(tm)
	tm.arranged = true
}

// tabs_manager_place_tab puts a tab right before or after another one. Tabs of a group stay
// together, so beside a tab of another group it only gets as near as its own group is.
tabs_manager_place_tab :: proc(tm: ^Tabs_Manager, tab_id, beside_id: u32, after: bool) -> bool {
	if tab_id == beside_id || tabs_manager_tab_index(tm, tab_id) < 0 || tabs_manager_tab_index(tm, beside_id) < 0 do return false
	tabs_manager_arrange(tm)
	from := tabs_manager_tab_index(tm, tab_id)
	_ = tabs_manager_move_tab(tm, from, _index_beside(from, tabs_manager_tab_index(tm, beside_id), after))
	tabs_manager_reorder_group_adjacent(tm)
	return true
}

// _index_beside is where an item ends up beside another once it was taken out of its place.
@(private)
_index_beside :: proc "contextless" (from, beside: int, after: bool) -> int {
	gap := beside + 1 if after else beside
	return gap - 1 if gap > from else gap
}

tabs_manager_get_active :: proc(tm: ^Tabs_Manager) -> (tab_idx: int, entry: ^Tab_Entry) {
	if tm == nil || tm.active_idx < 0 || tm.active_idx >= len(tm.entries) {
		return -1, nil
	}
	return tm.active_idx, &tm.entries[tm.active_idx]
}

// tabs_manager_tab_index: where the tab with this id is now (-1: gone). Ids are stable across
// reorders, indexes are not.
tabs_manager_tab_index :: proc(tm: ^Tabs_Manager, tab_id: u32) -> int {
	if tm == nil || tab_id == 0 do return -1
	for &tab, i in tm.entries do if tab.id == tab_id do return i
	return -1
}

// tab_entry_title: the tab's own title, or TAB_TITLE_FALLBACK while it has none.
tab_entry_title :: proc(entry: ^Tab_Entry) -> string {
	if entry == nil || entry.title_len <= 0 do return TAB_TITLE_FALLBACK
	return string(entry.title_buf[:entry.title_len])
}

// tabs_manager_display_title: the title to draw. Tabs within the same group that
// share a title are numbered in tab order, "(1) zsh" and "(2) zsh"; the number
// comes first so a cut-off title keeps it. The stored title stays as it is:
// termctl finds tabs by it.
tabs_manager_display_title :: proc(tm: ^Tabs_Manager, tab_idx: int, allocator := context.temp_allocator) -> string {
	if tm == nil || tab_idx < 0 || tab_idx >= len(tm.entries) do return TAB_TITLE_FALLBACK
	gid := tm.entries[tab_idx].group_id
	title := tab_entry_title(&tm.entries[tab_idx])
	number, count := 0, 0
	for &other, i in tm.entries {
		if other.group_id != gid || tab_entry_title(&other) != title do continue
		count += 1
		if i == tab_idx do number = count
	}
	if count < 2 do return title
	return fmt.aprintf("(%d) %s", number, title, allocator = allocator)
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
