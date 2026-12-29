package term

// Overview O3: Actions menu (⋯ / ⌘K) of one card or of the selected ones, Move-to-Group
// submenu, Group Color swatches, in-place Rename, and drag-to-reorder / drop-on-group.

import "core:fmt"
import "core:strings"
import "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import keymap "../../../packages/keymap"
import sess_feat "../../features/session"
import tabs_feat "../../features/tabs"

OVERVIEW_MENU_MAX_ITEMS :: 16
OVERVIEW_SUBMENU_MAX_ITEMS :: 64
OVERVIEW_RENAME_RESERVE :: 128

Overview_Menu_Cmd :: enum u64 {
	None = 0,
	Open, // what a click on the card does
	Open_In_Tab,
	Show_Popups,
	New_Tab_Here,
	Rename,
	Move_To_Group,
	Duplicate,
	Keep_In_Background,
	Color,
	Ungroup,
	Close,
	// Move-to-Group submenu items encode group_id + MOVE_GROUP_ID_BASE (0 = Remove from Group).
}

OVERVIEW_MOVE_GROUP_BASE :: u64(1000)
OVERVIEW_MOVE_NEW_GROUP  :: u64(999)

Overview_Menu_State :: struct {
	open:            bool,
	batch:           bool, // for the selected cards instead of target
	target:          Overview_Target,
	anchor:          gui.Layout_Rect,
	items:           [OVERVIEW_MENU_MAX_ITEMS]gui_widgets.Menu_Item,
	item_count:      int,
	swatches:        [tabs_feat.GROUP_COLOR_COUNT]gui.Color,

	submenu_open:    bool,
	submenu_anchor:  gui.Layout_Rect,
	submenu_items:   [OVERVIEW_SUBMENU_MAX_ITEMS]gui_widgets.Menu_Item,
	submenu_count:   int,

	pending_cmd:     u64,
	pending_swatch:  int, // -1 = none
	pending_close:   bool,
}

overview_menu_close :: proc(m: ^Overview_Menu_State) {
	if m == nil do return
	m.open = false
	m.batch = false
	m.submenu_open = false
	m.item_count = 0
	m.submenu_count = 0
	m.pending_cmd = 0
	m.pending_swatch = -1
	m.pending_close = false
}

// overview_menu_open opens the menu of target, or during multi-select that of all selected
// cards; there target matters only while none is selected: then it gets selected.
overview_menu_open :: proc(o: ^Overview_State, target: Overview_Target, anchor: gui.Layout_Rect) {
	if o == nil do return
	target := target
	if o.multi_select {
		if len(o.selected_ids) == 0 && overview_is_item(target.kind) do append(&o.selected_ids, _card_id(&target))
		if len(o.selected_ids) == 0 do return
	} else if !overview_is_item(target.kind) {
		return
	}
	overview_rename_cancel(o)
	overview_menu_close(&o.menu)
	o.menu.open = true
	o.menu.batch = o.multi_select
	o.menu.target = target
	o.menu.anchor = anchor
	o.menu.pending_swatch = -1
	o.stale = true
}

@(private = "file")
add :: proc(m: ^Overview_Menu_State, item: gui_widgets.Menu_Item) {
	if m.item_count < len(m.items) {
		m.items[m.item_count] = item
		m.item_count += 1
	}
}

@(private = "file")
add_sub :: proc(m: ^Overview_Menu_State, item: gui_widgets.Menu_Item) {
	if m.submenu_count < len(m.submenu_items) {
		m.submenu_items[m.submenu_count] = item
		m.submenu_count += 1
	}
}

@(private = "file")
key_of :: proc(app: ^Term_App, act: Action_Id) -> string {
	buf: [64]u8
	path := [1]keymap.Scope{keymap.ROOT}
	return strings.clone(term_action_label(&app.gui.keymap, act, path[:], TERM_HOST_PLATFORM, buf[:]), context.temp_allocator)
}

// _move_submenu_make lists the groups a tab can move to. in_group is the one it is in now,
// 0 = none, or several tabs.
@(private = "file")
_move_submenu_make :: proc(app: ^Term_App, m: ^Overview_Menu_State, in_group: u32) {
	OTHER_ITEMS :: 3 // the separator and the two below
	for &g in app.tabs_mgr.groups {
		if m.submenu_count >= len(m.submenu_items) - OTHER_ITEMS do break
		if g.id == in_group do continue
		name := strings.clone(tabs_feat.group_name(&g), context.temp_allocator)
		add_sub(m, {kind = .Action, id = OVERVIEW_MOVE_GROUP_BASE + u64(g.id), label = name})
	}
	if m.submenu_count > 0 do add_sub(m, {kind = .Separator})
	add_sub(m, {kind = .Action, id = OVERVIEW_MOVE_NEW_GROUP, label = "New Group…"})
	if in_group != 0 do add_sub(m, {kind = .Action, id = OVERVIEW_MOVE_GROUP_BASE, label = "Remove from Group"})
}

// _color_item is the swatch row; current is the colour in use, 0 = several.
@(private = "file")
_color_item :: proc(m: ^Overview_Menu_State, current: gui.Color) -> gui_widgets.Menu_Item {
	for i in 0 ..< tabs_feat.GROUP_COLOR_COUNT do m.swatches[i] = _menu_color(tabs_feat.group_color_at(i))
	return {
		kind     = .Swatches,
		id       = u64(Overview_Menu_Cmd.Color),
		label    = "Color",
		swatches = m.swatches[:],
		swatch   = current,
	}
}

// _targets_checked appends the targets of the selected cards, in the order on screen.
@(private = "file")
_targets_checked :: proc(o: ^Overview_State, out: ^[dynamic]Overview_Target) {
	for &card, i in o.cards do if overview_is_checked(o, card.id) do append(out, o.targets[i])
}

// _batch_menu_make fills the menu for the selected cards; it stays empty when nothing can be
// done with all of them.
@(private = "file")
_batch_menu_make :: proc(app: ^Term_App, m: ^Overview_Menu_State) {
	targets := make([dynamic]Overview_Target, context.temp_allocator)
	_targets_checked(&app.overview, &targets)
	if len(targets) == 0 do return

	kinds: bit_set[Overview_Target_Kind]
	local_sessions := 0 // a peer's program is not ended from here
	for target in targets {
		kinds += {target.kind}
		if target.kind == .Session && target.peer.len == 0 do local_sessions += 1
	}

	// _label is "Close Tab" for one and "Close 3 Tabs" for more.
	_label :: proc(verb: string, n: int, noun: string) -> string {
		return fmt.tprintf("%s %s", verb, noun) if n == 1 else fmt.tprintf("%s %d %ss", verb, n, noun)
	}
	close := gui_widgets.Menu_Item{kind = .Action, id = u64(Overview_Menu_Cmd.Close), danger = true}

	switch kinds {
	case {.Tab}:
		add(m, {kind = .Action, id = u64(Overview_Menu_Cmd.Move_To_Group), label = "Move to Group", submenu = true})
		add(m, {kind = .Action, id = u64(Overview_Menu_Cmd.Keep_In_Background), label = "Keep in Background"})
		add(m, {kind = .Separator})
		close.label = _label("Close", len(targets), "Tab")
		if m.submenu_open do _move_submenu_make(app, m, 0)
	case {.Group}:
		current: gui.Color
		for target, i in targets {
			g := tabs_feat.tabs_manager_find_group(&app.tabs_mgr, target.group_id)
			if g == nil do continue
			color := _menu_color(g.color)
			if i > 0 && color != current {
				current = 0
				break
			}
			current = color
		}
		add(m, _color_item(m, current))
		add(m, {kind = .Separator})
		add(m, {kind = .Action, id = u64(Overview_Menu_Cmd.Ungroup), label = _label("Ungroup", len(targets), "Group")})
		close.label = _label("Close", len(targets), "Group")
	case {.Popup}:
		close.label = _label("Close", len(targets), "Popup")
	case {.Session}:
		if local_sessions == 0 do return
		close.label = _label("Kill", local_sessions, "Session")
	case:
		close.label = _label("Close", len(targets), "Item")
	}
	add(m, close)
}

// overview_menu_sync builds menu items for the open menu into o.texts (context.temp_allocator).
overview_menu_sync :: proc(app: ^Term_App) {
	o := &app.overview
	m := &o.menu
	if !m.open do return

	m.item_count = 0
	m.submenu_count = 0

	if m.batch {
		_batch_menu_make(app, m)
		if m.item_count == 0 do overview_menu_close(m)
		return
	}

	switch m.target.kind {
	case .None, .Background, .New_Tab, .New_Group:
		overview_menu_close(m)
		return

	case .Tab:
		idx := tabs_feat.tabs_manager_tab_index(&app.tabs_mgr, m.target.tab_id)
		if idx < 0 {
			overview_menu_close(m)
			return
		}
		tab := &app.tabs_mgr.entries[idx]
		add(m, {kind = .Action, id = u64(Overview_Menu_Cmd.Open), label = "Open", shortcut = "↵"})
		if overview_popups(app, tab, nil) > 0 {
			add(m, {kind = .Action, id = u64(Overview_Menu_Cmd.Show_Popups), label = "Show Popups", shortcut = "→"})
		}
		add(m, {kind = .Action, id = u64(Overview_Menu_Cmd.Rename), label = "Rename…"})
		add(m, {kind = .Action, id = u64(Overview_Menu_Cmd.Move_To_Group), label = "Move to Group", submenu = true})
		add(m, {kind = .Action, id = u64(Overview_Menu_Cmd.Duplicate), label = "Duplicate"})
		add(m, {kind = .Action, id = u64(Overview_Menu_Cmd.Keep_In_Background), label = "Keep in Background", shortcut = key_of(app, .Tab_Detach)})
		add(m, {kind = .Separator})
		add(m, {kind = .Action, id = u64(Overview_Menu_Cmd.Close), label = "Close Tab", shortcut = key_of(app, .Tab_Close), danger = true})

		if m.submenu_open do _move_submenu_make(app, m, tab.group_id)

	case .Group:
		g := tabs_feat.tabs_manager_find_group(&app.tabs_mgr, m.target.group_id)
		if g == nil {
			overview_menu_close(m)
			return
		}
		add(m, {kind = .Action, id = u64(Overview_Menu_Cmd.Open), label = "Open", shortcut = "↵"})
		add(m, {kind = .Action, id = u64(Overview_Menu_Cmd.New_Tab_Here), label = "New Tab Here", shortcut = key_of(app, .Tab_New)})
		add(m, {kind = .Action, id = u64(Overview_Menu_Cmd.Rename), label = "Rename…"})
		add(m, _color_item(m, _menu_color(g.color)))
		add(m, {kind = .Separator})
		add(m, {kind = .Action, id = u64(Overview_Menu_Cmd.Ungroup), label = "Ungroup Tabs"})
		add(m, {kind = .Action, id = u64(Overview_Menu_Cmd.Close), label = "Close Group", shortcut = key_of(app, .Tab_Close), danger = true})

	case .Popup:
		add(m, {kind = .Action, id = u64(Overview_Menu_Cmd.Open), label = "Open", shortcut = "↵"})
		add(m, {kind = .Separator})
		add(m, {kind = .Action, id = u64(Overview_Menu_Cmd.Close), label = "Close Popup", danger = true})

	case .Session:
		add(m, {kind = .Action, id = u64(Overview_Menu_Cmd.Open), label = "Peek", shortcut = "↵"})
		add(m, {kind = .Action, id = u64(Overview_Menu_Cmd.Open_In_Tab), label = "Open in Tab"})
		if m.target.peer.len == 0 {
			add(m, {kind = .Separator})
			add(m, {kind = .Action, id = u64(Overview_Menu_Cmd.Close), label = "Kill Session", danger = true})
		}
	}
}

// overview_menu_build renders the open menu (and optional submenu) on top of the Overview.
overview_menu_build :: proc(ui: ^gui.Ui, o: ^Overview_State) {
	m := &o.menu
	if !m.open || m.item_count == 0 do return

	mtheme := term_menu_theme(term_palette())
	res := gui_widgets.menu(ui, {
		anchor = m.anchor,
		items  = m.items[:m.item_count],
		theme  = mtheme,
	}, key = 1)
	if res.activated {
		if res.item_id == u64(Overview_Menu_Cmd.Move_To_Group) {
			m.submenu_open = true
			m.submenu_anchor = res.item_rect
			o.stale = true
		} else {
			m.pending_cmd = res.item_id
			m.pending_swatch = res.swatch_index
		}
	} else if res.closed && !m.submenu_open {
		m.pending_close = true
	}

	if m.submenu_open && m.submenu_count > 0 {
		sub := gui_widgets.menu(ui, {
			anchor = m.submenu_anchor,
			items  = m.submenu_items[:m.submenu_count],
			theme  = mtheme,
		}, key = 2)
		if sub.activated {
			m.pending_cmd = sub.item_id
			m.pending_swatch = -1
		} else if sub.closed {
			m.submenu_open = false
			o.stale = true
		}
	}
}

// overview_menu_run executes any pending menu action or close.
overview_menu_run :: proc(app: ^Term_App) -> bool {
	o := &app.overview
	m := &o.menu
	if !m.open do return false

	if m.pending_close {
		overview_menu_close(m)
		o.stale = true
		return true
	}
	if m.pending_cmd == 0 do return false

	cmd_id := m.pending_cmd
	swatch_idx := m.pending_swatch
	target := m.target
	// What acts on several cards runs over targets: the selected ones, or just target.
	targets := make([dynamic]Overview_Target, context.temp_allocator)
	if m.batch {
		_targets_checked(o, &targets)
		target = {}
		overview_multi_select_exit(o)
	} else {
		append(&targets, target)
	}
	overview_menu_close(m)
	o.stale = true

	if cmd_id == OVERVIEW_MOVE_NEW_GROUP {
		if len(targets) > 0 && targets[0].kind == .Tab {
			if gid, ok := tabs_feat.tabs_manager_create_group(&app.tabs_mgr, "New Group", .Named); ok {
				for tab in targets do _ = app_move_tab_to_group(app, tab.tab_id, gid)
				if place := overview_place(o); place != nil && place.level == .Groups {
					overview_rename_begin(app, {kind = .Group, group_id = gid})
				}
			}
		}
		return true
	}
	if cmd_id >= OVERVIEW_MOVE_GROUP_BASE {
		gid := u32(cmd_id - OVERVIEW_MOVE_GROUP_BASE)
		for tab in targets do if tab.kind == .Tab do _ = app_move_tab_to_group(app, tab.tab_id, gid)
		return true
	}

	switch Overview_Menu_Cmd(cmd_id) {
	case .None, .Move_To_Group:
	case .Open:
		_activate(app, &target)
	case .Open_In_Tab:
		if target.kind == .Session && app_attach_background_session(app, target.session_id, sess_feat.registry_text(&target.peer)) do overview_close(o)
	case .Show_Popups:
		if target.kind == .Tab do _push(o, Overview_Place{level = .Popups, tab_id = target.tab_id})
	case .New_Tab_Here:
		if target.kind == .Group {
			count := len(app.tabs_mgr.entries)
			app_execute_action(app, .Tab_New)
			if len(app.tabs_mgr.entries) > count {
				overview_close(o)
				if _, tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr); tab != nil {
					_ = tabs_feat.tabs_manager_assign_tab_group(&app.tabs_mgr, tab.id, target.group_id, true)
				}
			}
		}
	case .Rename:
		overview_rename_begin(app, target)
	case .Duplicate:
		if target.kind == .Tab {
			if idx := tabs_feat.tabs_manager_tab_index(&app.tabs_mgr, target.tab_id); idx >= 0 {
				if app_duplicate_tab(app, idx) do overview_close(o)
			}
		}
	case .Keep_In_Background:
		for tab in targets {
			if tab.kind != .Tab do continue
			if idx := tabs_feat.tabs_manager_tab_index(&app.tabs_mgr, tab.tab_id); idx >= 0 {
				app_select_tab(app, idx)
				app_execute_action(app, .Tab_Detach)
			}
		}
	case .Color:
		for group in targets {
			if group.kind == .Group && swatch_idx >= 0 do _ = tabs_feat.tabs_manager_set_group_color(&app.tabs_mgr, group.group_id, swatch_idx)
		}
	case .Ungroup:
		for group in targets do if group.kind == .Group do _ = tabs_feat.tabs_manager_ungroup(&app.tabs_mgr, group.group_id)
	case .Close:
		if target.kind != .None do _close_target(app, &target)
		else do overview_close_targets(app, targets[:])
	}
	return true
}

// ----------------------------------------------------------------------------
// In-place Rename
// ----------------------------------------------------------------------------

overview_rename_begin :: proc(app: ^Term_App, target: Overview_Target) {
	o := &app.overview
	overview_menu_close(&o.menu)
	name: string
	#partial switch target.kind {
	case .Tab:
		if idx := tabs_feat.tabs_manager_tab_index(&app.tabs_mgr, target.tab_id); idx >= 0 {
			name = tabs_feat.tab_entry_title(&app.tabs_mgr.entries[idx])
		} else {
			return
		}
	case .Group:
		if g := tabs_feat.tabs_manager_find_group(&app.tabs_mgr, target.group_id); g != nil {
			name = tabs_feat.group_name(g)
		} else {
			return
		}
	case:
		return
	}
	o.rename_target = target
	clear(&o.rename_buf)
	append(&o.rename_buf, ..transmute([]u8)name)
	o.stale = true
}

overview_rename_cancel :: proc(o: ^Overview_State) {
	if o == nil || o.rename_target.kind == .None do return
	close_now := o.close_after_rename
	o.close_after_rename = false
	o.rename_target = {}
	clear(&o.rename_buf)
	o.stale = true
	if close_now do overview_close(o)
}

overview_rename_commit :: proc(app: ^Term_App) {
	o := &app.overview
	target := o.rename_target
	if target.kind == .None do return
	trimmed := strings.trim_space(string(o.rename_buf[:]))
	if len(trimmed) > 0 {
		#partial switch target.kind {
		case .Tab:
			if idx := tabs_feat.tabs_manager_tab_index(&app.tabs_mgr, target.tab_id); idx >= 0 {
				_ = tabs_feat.tabs_manager_set_custom_title(&app.tabs_mgr, idx, _cut_utf8(trimmed, tabs_feat.TAB_TITLE_MAX))
			}
		case .Group:
			_ = tabs_feat.tabs_manager_rename_group(&app.tabs_mgr, target.group_id, trimmed)
		}
	}
	overview_rename_cancel(o)
}

// ----------------------------------------------------------------------------
// Drag-to-reorder & drop-on-group
// ----------------------------------------------------------------------------

overview_apply_drop :: proc(app: ^Term_App, drag: Overview_Target, drop_index: int, dropped_on: Overview_Target) {
	o := &app.overview
	if dropped_on.kind == .Group && drag.kind == .Tab {
		_ = app_move_tab_to_group(app, drag.tab_id, dropped_on.group_id)
		o.stale = true
		return
	}
	if drop_index < 0 || drop_index > len(o.targets) do return

	// Find an adjacent target of the same kind at the drop gap.
	beside: Overview_Target
	after: bool
	if drop_index < len(o.targets) && o.targets[drop_index].kind == drag.kind {
		beside = o.targets[drop_index]
		after = false
	} else if drop_index > 0 && o.targets[drop_index - 1].kind == drag.kind {
		beside = o.targets[drop_index - 1]
		after = true
	} else {
		return
	}

	#partial switch drag.kind {
	case .Tab:
		_ = tabs_feat.tabs_manager_place_tab(&app.tabs_mgr, drag.tab_id, beside.tab_id, after)
	case .Group:
		_ = tabs_feat.tabs_manager_place_group(&app.tabs_mgr, drag.group_id, beside.group_id, after)
	}
	o.stale = true
}

// _overview_actions_key formats the Overview_Actions binding from the gui keymap.
@(private)
_overview_actions_key :: proc(app: ^Term_App, buf: []u8) -> string {
	path := [1]keymap.Scope{keymap.ROOT}
	return term_action_label(&app.gui.keymap, .Overview_Actions, path[:], TERM_HOST_PLATFORM, buf)
}

@(private = "file")
_menu_color :: proc "contextless" (c: [4]f32) -> gui.Color {
	return gui.rgba(
		u8(clamp(c[0], 0, 1) * 255 + 0.5),
		u8(clamp(c[1], 0, 1) * 255 + 0.5),
		u8(clamp(c[2], 0, 1) * 255 + 0.5),
		u8(clamp(c[3], 0, 1) * 255 + 0.5),
	)
}
