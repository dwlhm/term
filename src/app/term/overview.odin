package term

// The Overview: groups, tabs, popups and background sessions as cards over the whole window,
// except the top bar: that one keeps showing, and working for, the tab that is open.
//
// Every level is the same thing, a list of targets that become cards (overview_cards.odin)
// for gui_widgets.overview. A stack of places is the breadcrumb: drilling in pushes a place,
// Esc pops it.
//
// One frame goes: app_overview_sync brings the cards up to date, overview_build shows them
// and keeps what the person did as a pending action, app_overview_run carries it out
// before the next frame. Nothing changes tabs while a frame is being built.

import "core:mem"
import "core:fmt"
import "core:os"
import "core:strings"
import "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import pipeline "../../../packages/composer/pipeline"
import scheduler "../../../packages/composer/scheduler"
import rt "../../features/session_runtime"
import sess_feat "../../features/session"
import snapshot "../../core/render/snapshot"
import tabs_feat "../../features/tabs"

// The deepest way in: Groups, Tabs, all Tabs (Search All Groups), Popups.
OVERVIEW_MAX_DEPTH :: 4

// The shortcuts that work while the Overview is open.
OVERVIEW_SHORTCUTS :: bit_set[Action_Id]{
	.Tab_Overview_Toggle, .Tab_List_Toggle, .Sessions_Toggle, .Command_Center_Toggle,
	.Overview_Actions, .Tab_New, .Toggle_Fullscreen, .Settings_Toggle, .App_Quit,
}

@(private = "file")
FILTER_RESERVE :: 256
@(private = "file")
SELECTED_RESERVE :: 64
@(private = "file")
ARENA_BLOCK :: 64 * mem.Kilobyte

Overview_Level :: enum u8 {
	Groups, // groups, the tabs in none, and the background sessions as one card
	Tabs, // of one group, or every tab
	Popups, // of one tab
	Background,
	Waiting, // tabs that failed, need a person, or have something unread
}

Overview_Place :: struct {
	level:    Overview_Level,
	group_id: u32, // Tabs: 0 = every tab
	tab_id:   u32, // Popups
	card_id:  u64, // selected when this place was left
}

Overview_Target_Kind :: enum u8 { None, Group, Tab, Popup, Session, Background, New_Tab, New_Group }

// Overview_Target is what a card stands for, by stable ids: it may be gone when used.
Overview_Target :: struct {
	kind:       Overview_Target_Kind,
	group_id:   u32,
	tab_id:     u32,
	pane_id:    u32, // Popup: the root pane of its session
	surface_id: u16,
	session_id: u32,
	peer:       sess_feat.Registry_Text, // Session: "" = this machine
}

Overview_Action_Kind :: enum u8 {
	None, Activate, Close, Show_Popups, Breadcrumb, Escape, Search_All,
	Open_Menu, Start_Rename, Rename_Commit, Rename_Cancel, Drop,
}

Overview_Action :: struct {
	kind:        Overview_Action_Kind,
	target:      Overview_Target, // Activate, Close, Show_Popups, Open_Menu, Start_Rename, Drop (dragged)
	drop_target: Overview_Target, // Drop (dropped_on)
	drop_index:  int,             // Drop (gap index)
	anchor:      gui.Layout_Rect, // Open_Menu
	crumb:       int,             // Breadcrumb
}

// Overview_Batch is the rest of a batch close that waits for a dialog's answer.
Overview_Batch :: struct {
	kills:  [dynamic]u32, // background sessions of this machine; the first is the one being asked about
	groups: [dynamic]u32, // to remove once their tabs are closed
}

// Overview_State must not move after init: props points into it.
Overview_State :: struct {
	stack:            [OVERVIEW_MAX_DEPTH]Overview_Place,
	depth:            int, // 0 = closed
	covered:          bool, // a Term dialog or a peek is in front: nothing done to the cards counts
	stale:            bool, // the cards do not match the place or the filter yet
	filter:             [dynamic]u8,
	rename_buf:         [dynamic]u8,
	rename_target:      Overview_Target,
	close_after_rename: bool, // true when Overview was opened solely for a top-bar Rename Group
	menu:               Overview_Menu_State,
	last_menu_anchor: gui.Layout_Rect,
	selected:         int,
	multi_select:     bool,
	selected_ids:     [dynamic]u64, // the checked cards, in no order; all are in cards after a sync
	batch:            Overview_Batch,
	targets:          [dynamic]Overview_Target,
	cards:            [dynamic]gui_widgets.Overview_Card, // targets[i] is cards[i]'s
	crumbs:           [OVERVIEW_MAX_DEPTH]gui_widgets.Overview_Crumb,
	hints:            [2]gui_widgets.Overview_Hint,
	props:            gui_widgets.Overview_Props,
	pending:          Overview_Action,
	content:          u64, // hash of what the last sync made
	texts:            mem.Dynamic_Arena, // every string of the cards and props
	home:             string,
}

overview_init :: proc(o: ^Overview_State, allocator := context.allocator) {
	if o == nil do return
	o^ = {}
	o.filter = make([dynamic]u8, 0, FILTER_RESERVE, allocator)
	o.rename_buf = make([dynamic]u8, 0, OVERVIEW_RENAME_RESERVE, allocator)
	o.selected_ids = make([dynamic]u64, 0, SELECTED_RESERVE, allocator)
	o.batch.kills = make([dynamic]u32, 0, SELECTED_RESERVE, allocator)
	o.batch.groups = make([dynamic]u32, 0, SELECTED_RESERVE, allocator)
	o.targets = make([dynamic]Overview_Target, allocator)
	o.cards = make([dynamic]gui_widgets.Overview_Card, allocator)
	// A larger text gets memory of its own until the next sync.
	mem.dynamic_arena_init(&o.texts, allocator, allocator, ARENA_BLOCK, ARENA_BLOCK)
	o.home = os.get_env(rt.HOME_ENV, allocator)
	o.props = {
		filter   = &o.filter,
		selected = &o.selected,
		theme    = overview_theme(),
	}
}

overview_destroy :: proc(o: ^Overview_State) {
	if o == nil do return
	allocator := o.filter.allocator
	delete(o.filter)
	delete(o.rename_buf)
	delete(o.selected_ids)
	delete(o.batch.kills)
	delete(o.batch.groups)
	delete(o.targets)
	delete(o.cards)
	if o.texts.block_allocator.procedure != nil do mem.dynamic_arena_destroy(&o.texts)
	delete(o.home, allocator)
	o^ = {}
}

overview_is_open :: proc(o: ^Overview_State) -> bool {
	return o != nil && o.depth > 0
}

// overview_is_shown: true while the Overview is open (Term dialogs now render on top in gui).
overview_is_shown :: proc(o: ^Overview_State) -> bool {
	return overview_is_open(o)
}

// overview_has_work: something waits for app_overview_run or app_overview_sync.
overview_has_work :: proc(o: ^Overview_State) -> bool {
	return overview_is_open(o) && (o.stale || o.pending.kind != .None || o.menu.pending_cmd != 0 || o.menu.pending_close)
}

overview_place :: proc(o: ^Overview_State) -> ^Overview_Place {
	return &o.stack[o.depth - 1] if overview_is_open(o) else nil
}

overview_close :: proc(o: ^Overview_State) {
	if !overview_is_open(o) do return
	o.depth = 0
	o.close_after_rename = false
	o.pending = {}
	overview_menu_close(&o.menu)
	overview_rename_cancel(o)
	_forget_cards(o)
	clear(&o.filter)
}

// overview_is_item: a card that stands for something to act on, so it has an Actions menu and
// can be selected with others.
overview_is_item :: proc(kind: Overview_Target_Kind) -> bool {
	switch kind {
	case .Group, .Tab, .Popup, .Session:           return true
	case .None, .Background, .New_Tab, .New_Group: return false
	}
	return false
}

overview_is_checked :: proc(o: ^Overview_State, card_id: u64) -> bool {
	for id in o.selected_ids do if id == card_id do return true
	return false
}

overview_multi_select_exit :: proc(o: ^Overview_State) {
	o.multi_select = false
	clear(&o.selected_ids)
	o.stale = true
}

@(private = "file")
_multi_select_begin :: proc(o: ^Overview_State, card_id: u64) {
	overview_rename_cancel(o)
	o.multi_select = true
	clear(&o.selected_ids)
	append(&o.selected_ids, card_id)
	o.stale = true
}

@(private = "file")
_multi_select_toggle :: proc(o: ^Overview_State, card_id: u64) {
	o.stale = true
	for id, i in o.selected_ids do if id == card_id {
		unordered_remove(&o.selected_ids, i)
		return
	}
	append(&o.selected_ids, card_id)
}

// _forget_cards makes the next sync select by the place's card_id. Leaving a place this way
// ends multi-select: its cards are not on screen any more.
@(private = "file")
_forget_cards :: proc(o: ^Overview_State) {
	overview_multi_select_exit(o)
	clear(&o.targets)
	clear(&o.cards)
	o.props.cards = nil
	o.selected = 0
	o.stale = true
}

@(private)
_push :: proc(o: ^Overview_State, place: Overview_Place, keep_filter := false) {
	if o.depth >= len(o.stack) do return
	if o.selected >= 0 && o.selected < len(o.cards) do overview_place(o).card_id = o.cards[o.selected].id
	o.stack[o.depth] = place
	o.depth += 1
	if !keep_filter do clear(&o.filter)
	_forget_cards(o)
}

// _pop_to leaves the places above depth; 0 closes.
@(private = "file")
_pop_to :: proc(o: ^Overview_State, depth: int) {
	if depth <= 0 {
		overview_close(o)
		return
	}
	o.depth = min(depth, o.depth)
	clear(&o.filter)
	_forget_cards(o)
}

// ----------------------------------------------------------------------------
// The frame
// ----------------------------------------------------------------------------

// overview_first_crumb is the place the first breadcrumb names. The Group List has no name
// of its own, and a root needs no breadcrumb.
overview_first_crumb :: proc(o: ^Overview_State) -> int {
	return 1 if o.stack[0].level == .Groups else 0
}

// overview_build shows the cards of the last sync and keeps what was done with them.
overview_build :: proc(ui: ^gui.Ui, o: ^Overview_State) {
	props := o.props
	props.non_modal = true
	res := gui_widgets.overview(ui, props)
	o.last_menu_anchor = res.menu_anchor
	if res.filter_changed do o.stale = true

	action: Overview_Action
	switch {
	case res.rename_committed:        action.kind = .Rename_Commit
	case res.rename_cancelled:        action.kind = .Rename_Cancel
	case res.reordered || res.dropped_on_id != 0:
		action = {
			kind        = .Drop,
			target      = _target_of(o, res.drag_id),
			drop_target = _target_of(o, res.dropped_on_id),
			drop_index  = res.drop_index,
		}
	case res.menu_clicked:            action = {kind = .Open_Menu, target = _target_of(o, res.menu_id), anchor = res.menu_anchor}
	case res.double_clicked_id != 0:  action = {kind = .Start_Rename, target = _target_of(o, res.double_clicked_id)}
	case res.closed:                  action = {kind = .Close, target = _target_of(o, res.closed_id)}
	case res.sub_clicked:             action = {kind = .Show_Popups, target = _target_of(o, res.sub_id)}
	case res.activated:               action = {kind = .Activate, target = _target_of(o, res.activated_id)}
	case res.breadcrumb_clicked >= 0: action = {kind = .Breadcrumb, crumb = res.breadcrumb_clicked}
	case res.hint_clicked >= 0:
		if o.rename_target.kind != .None {
			if res.hint_clicked == 0 do action.kind = .Rename_Commit
		} else if o.multi_select {
			// The first one only counts.
			if res.hint_clicked == 1 do action = {kind = .Open_Menu, anchor = res.menu_anchor}
		} else if o.selected >= 0 && o.selected < len(o.targets) {
			switch res.hint_clicked {
			case 0: action = {kind = .Activate, target = o.targets[o.selected]}
			case 1: action = {kind = .Open_Menu, target = o.targets[o.selected], anchor = res.menu_anchor}
			}
		}
	case res.empty_primary_clicked:   action.kind = .Search_All
	case res.esc_pressed:             action.kind = .Escape
	}
	// While a modal dialog or a peek covers the Overview, do not act on Overview events.
	if o.covered do return
	if o.pending.kind == .None do o.pending = action
	if res.long_pressed do _multi_select_begin(o, res.long_pressed_id)
	if res.toggled && o.multi_select do _multi_select_toggle(o, res.toggled_id)

	overview_menu_build(ui, o)
}

@(private = "file")
_target_of :: proc(o: ^Overview_State, card_id: u64) -> Overview_Target {
	for card, i in o.cards do if card.id == card_id do return o.targets[i]
	return {}
}

// app_overview_sync brings the cards up to date with the app. It runs before every gui frame
// and asks for one only when something on the cards changed.
app_overview_sync :: proc(app: ^Term_App) {
	o := &app.overview
	_batch_continue(app)
	o.covered = app.quit.dialog.anim.visible || app.takeover.anim.visible || app.peek.active
	if !overview_is_open(o) do return

	// The arena keeps its memory, so a sync that changes nothing allocates nothing.
	mem.dynamic_arena_reset(&o.texts)
	context.temp_allocator = mem.dynamic_arena_allocator(&o.texts)

	for !_place_exists(app, overview_place(o)) {
		_pop_to(o, o.depth - 1)
		if !overview_is_open(o) do return
	}

	wanted := overview_place(o).card_id
	if o.selected >= 0 && o.selected < len(o.cards) do wanted = o.cards[o.selected].id
	overview_cards_make(app)
	overview_menu_sync(app)
	for card, i in o.cards do if card.id == wanted do o.selected = i
	o.selected = clamp(o.selected, 0, max(len(o.cards) - 1, 0))

	content := overview_content_hash(o)
	if o.stale || content != o.content do gui.invalidate(&app.gui.ui)
	o.content = content
	o.stale = false
}

// _place_exists is false for a place whose group or tab is gone, or that ran empty.
@(private = "file")
_place_exists :: proc(app: ^Term_App, place: ^Overview_Place) -> bool {
	switch place.level {
	case .Groups, .Waiting:
		return true
	case .Tabs:
		return place.group_id == 0 || tabs_feat.tabs_manager_find_group(&app.tabs_mgr, place.group_id) != nil
	case .Popups:
		idx := tabs_feat.tabs_manager_tab_index(&app.tabs_mgr, place.tab_id)
		return idx >= 0 && overview_popups(app, &app.tabs_mgr.entries[idx], nil) > 0
	case .Background:
		// Opened by its shortcut it says that there are none.
		return app.overview.depth == 1 || sess_feat.session_registry_count(&app.session_reg) > 0
	}
	return false
}

// ----------------------------------------------------------------------------
// Opening and acting
// ----------------------------------------------------------------------------

// app_overview_toggle opens the Overview at root, or closes it when root is what is open.
app_overview_toggle :: proc(app: ^Term_App, root: Overview_Place) {
	o := &app.overview
	if overview_is_open(o) && o.stack[0].level == root.level {
		overview_close(o)
		return
	}
	if app.cmd_center.visible do command_center_close(&app.cmd_center)
	if app.search.active do app_search_close(app)
	overview_close(o)
	o.stack[0] = root
	o.depth = 1
	_forget_cards(o)
	if root.level == .Background do _ = sess_feat.session_registry_clear_attention(&app.session_reg)

	// The active tab's own picture is from when it was last left, or none. It is taken from
	// the terminal layer in the coming frame; until then the card shows no picture.
	if _, active := tabs_feat.tabs_manager_get_active(&app.tabs_mgr); active != nil {
		snapshot.snapshot_drop(&app.composer.snapshots, snapshot.Snapshot_Key(active.id))
	}
	app.composer.capture_drawn = true
	pipeline.composer_pipeline_mark_dirty(&app.composer.pipe, TERMINAL_LAYER_ID)
	scheduler.scheduler_mark_damage(&app.composer.sched, TERMINAL_LAYER_ID)
}

// app_overview_open_waiting shows the list of waiting tabs, whatever the Overview showed before.
app_overview_open_waiting :: proc(app: ^Term_App) {
	if place := overview_place(&app.overview); place != nil && place.level == .Waiting do return
	overview_close(&app.overview)
	app_overview_toggle(app, {level = .Waiting})
}

// app_overview_open_popups shows the popups of the active tab, whatever the Overview showed
// before. Without popups there is nothing to show, and nothing changes.
app_overview_open_popups :: proc(app: ^Term_App) {
	_, tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	if tab == nil || overview_popups(app, tab, nil) == 0 do return
	if place := overview_place(&app.overview); place != nil && place.level == .Popups && place.tab_id == tab.id do return
	overview_close(&app.overview)
	app_overview_toggle(app, {level = .Popups, tab_id = tab.id})
}

// app_overview_home is the Overview root (Group List), always reachable via ⇧⌘O
// even when the window has no groups yet (so "+ New Group" is always one step away).
app_overview_home :: proc(app: ^Term_App) -> Overview_Place {
	return {level = .Groups}
}

// app_startup_overview_check opens Overview Root once on launch when prior
// background sessions (or groups) already exist; fresh launches stay on the terminal.
app_startup_overview_check :: proc(app: ^Term_App) {
	if app == nil || !app.startup_overview_check do return
	app.startup_overview_check = false
	if overview_is_open(&app.overview) || app.cmd_center.visible || app.quit.dialog.anim.visible || app.takeover.anim.visible do return
	if sess_feat.session_registry_count(&app.session_reg) > 0 || len(app.tabs_mgr.groups) > 0 {
		app_overview_toggle(app, {level = .Groups})
		if bg_n := sess_feat.session_registry_count(&app.session_reg); bg_n > 0 {
			msg_buf: [64]u8
			msg := fmt.bprintf(msg_buf[:], "%d background %s still running", bg_n, "session is" if bg_n == 1 else "sessions are")
			app_show_tab_notice(app, msg, "Open BACKGROUND to resume")
		}
		app_mark_chrome_dirty(app)
	}
}

// app_overview_run carries out what was done in the last frame.
app_overview_run :: proc(app: ^Term_App) -> (ran: bool) {
	o := &app.overview
	if !overview_is_open(o) do return false
	if overview_menu_run(app) do return true

	action := o.pending
	o.pending = {}

	switch action.kind {
	case .None:
		return false
	case .Activate:
		_activate(app, &action.target)
	case .Close:
		_close_target(app, &action.target)
	case .Show_Popups:
		_push(o, {level = .Popups, tab_id = action.target.tab_id})
	case .Open_Menu:
		overview_menu_open(o, action.target, action.anchor)
	case .Start_Rename:
		overview_rename_begin(app, action.target)
	case .Rename_Commit:
		overview_rename_commit(app)
	case .Rename_Cancel:
		overview_rename_cancel(o)
	case .Drop:
		overview_apply_drop(app, action.target, action.drop_index, action.drop_target)
	case .Breadcrumb:
		// From top-level All Tabs, breadcrumb 0 ("Groups") jumps directly to Overview root.
		if o.depth == 1 && o.stack[0].level == .Tabs && o.stack[0].group_id == 0 {
			if action.crumb == 0 {
				o.stack[0] = {level = .Groups}
				o.depth = 1
				_forget_cards(o)
			} else {
				overview_close(o)
			}
			break
		}
		// The last one names the open place: like Esc without a filter, it goes up.
		place := overview_first_crumb(o) + action.crumb
		_pop_to(o, min(place + 1, o.depth - 1))
	case .Escape:
		switch {
		case o.menu.submenu_open:
			o.menu.submenu_open = false
			o.stale = true
		case o.menu.open:
			overview_menu_close(&o.menu)
			o.stale = true
		case o.rename_target.kind != .None:
			overview_rename_cancel(o)
		case o.multi_select:
			overview_multi_select_exit(o)
		case len(o.filter) > 0:
			clear(&o.filter)
			o.stale = true
		case:
			_pop_to(o, o.depth - 1)
		}
	case .Search_All:
		_push(o, {level = .Tabs}, keep_filter = true)
	}
	return true
}

@(private)
_activate :: proc(app: ^Term_App, target: ^Overview_Target) {
	o := &app.overview
	switch target.kind {
	case .None:
	case .Group:
		_push(o, {level = .Tabs, group_id = target.group_id})
	case .Background:
		_push(o, {level = .Background})
		_ = sess_feat.session_registry_clear_attention(&app.session_reg)
	case .Tab:
		idx := tabs_feat.tabs_manager_tab_index(&app.tabs_mgr, target.tab_id)
		if idx < 0 do return
		overview_close(o)
		app_select_tab(app, idx)
	case .Popup:
		if app_focus_popup(app, target.pane_id, target.surface_id) do overview_close(o)
	case .Session:
		_ = app_peek_open(app, target.session_id, sess_feat.registry_text(&target.peer))
	case .New_Tab:
		app_overview_new_tab(app)
	case .New_Group:
		if gid, ok := tabs_feat.tabs_manager_create_group(&app.tabs_mgr, "New Group", .Named); ok {
			o.stale = true
			overview_rename_begin(app, {kind = .Group, group_id = gid})
		}
	}
}

@(private)
_close_target :: proc(app: ^Term_App, target: ^Overview_Target) {
	switch target.kind {
	case .None, .Background, .New_Tab, .New_Group: // their cards have no close button
	case .Group:
		app_request_close_group(app, target.group_id)
	case .Tab:
		app_request_close_tabs(app, tabs_feat.tabs_manager_tab_index(&app.tabs_mgr, target.tab_id))
	case .Popup:
		app_close_popup(app, target.pane_id, target.surface_id)
	case .Session:
		if target.peer.len == 0 do app_request_kill_session(app, target.session_id)
	}
}

// overview_close_targets closes several targets, with one dialog for all the tabs among them
// and those of the groups. Sessions are asked about one after the other, as the dialog for
// them holds one; the first that is kept ends the round.
overview_close_targets :: proc(app: ^Term_App, targets: []Overview_Target) {
	if app.quit.phase != .Idle do return
	b := &app.overview.batch
	clear(&b.kills)
	clear(&b.groups)
	tab_idxs := make([dynamic]int, context.temp_allocator)
	for &target in targets {
		switch target.kind {
		case .None, .Background, .New_Tab, .New_Group:
		case .Popup:
			_close_target(app, &target)
		case .Session:
			if target.peer.len == 0 do append(&b.kills, target.session_id)
		case .Tab:
			append(&tab_idxs, tabs_feat.tabs_manager_tab_index(&app.tabs_mgr, target.tab_id))
		case .Group:
			append(&b.groups, target.group_id)
			for &tab, i in app.tabs_mgr.entries do if tab.group_id == target.group_id do append(&tab_idxs, i)
		}
	}
	if len(b.kills) > 0 do app_request_kill_session(app, b.kills[0])
	if len(tab_idxs) > 0 do app_request_close_tabs(app, ..tab_idxs[:])
	else do _batch_remove_groups(app) // nothing to ask about
	_batch_continue(app)
}

// _batch_continue goes on with a batch close once no dialog is open or on its way.
@(private = "file")
_batch_continue :: proc(app: ^Term_App) {
	b := &app.overview.batch
	if app.quit.phase != .Idle do return
	if len(b.groups) > 0 {
		// Tabs that are still there mean that the person cancelled: the groups stay too.
		cancelled := false
		for id in app.quit.tab_ids[:app.quit.tab_n] do if tabs_feat.tabs_manager_tab_index(&app.tabs_mgr, id) >= 0 do cancelled = true
		if cancelled do clear(&b.groups)
		else do _batch_remove_groups(app)
	}
	for len(b.kills) > 0 && app.quit.phase == .Idle {
		// Still listed after its dialog: it was kept, or could not be killed.
		if sess_feat.session_registry_find(&app.session_reg, b.kills[0], "") != nil {
			clear(&b.kills)
			return
		}
		ordered_remove(&b.kills, 0)
		if len(b.kills) > 0 do app_request_kill_session(app, b.kills[0])
	}
}

// _batch_remove_groups: a group that still has a tab, e.g. one that joined it while the
// dialog was open, stays.
@(private = "file")
_batch_remove_groups :: proc(app: ^Term_App) {
	b := &app.overview.batch
	for id in b.groups {
		if tabs_feat.tabs_manager_tab_count_for_group(&app.tabs_mgr, id) == 0 do _ = tabs_feat.tabs_manager_remove_group(&app.tabs_mgr, id)
	}
	clear(&b.groups)
}

// app_overview_shortcut runs the shortcuts that mean something else while the Overview is open.
app_overview_shortcut :: proc(app: ^Term_App, action: Action_Id) -> (handled: bool) {
	o := &app.overview
	if !overview_is_open(o) do return false
	#partial switch action {
	case .Tab_New:
		app_overview_new_tab(app)
		return true
	case .Overview_Actions:
		if o.menu.open {
			overview_menu_close(&o.menu)
			o.stale = true
			return true
		}
		if o.multi_select {
			overview_menu_open(o, {}, o.last_menu_anchor)
		} else if o.selected >= 0 && o.selected < len(o.targets) {
			overview_menu_open(o, o.targets[o.selected], o.last_menu_anchor)
		}
		return true
	}
	return false
}

// app_overview_new_tab opens a tab, in the group whose Tab List is open, and shows it.
app_overview_new_tab :: proc(app: ^Term_App) {
	group_id: u32
	if place := overview_place(&app.overview); place != nil && place.level == .Tabs do group_id = place.group_id
	count := len(app.tabs_mgr.entries)
	app_execute_action(app, .Tab_New)
	if len(app.tabs_mgr.entries) == count do return // no session came; the cards stay
	overview_close(&app.overview)
	if _, tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr); tab != nil && group_id != 0 {
		_ = tabs_feat.tabs_manager_assign_tab_group(&app.tabs_mgr, tab.id, group_id, true)
	}
}

// overview_query is the filter as command_center_score wants it, in temp memory.
overview_query :: proc(o: ^Overview_State) -> string {
	return strings.to_lower(strings.trim_space(string(o.filter[:])), context.temp_allocator)
}
