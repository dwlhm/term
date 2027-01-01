package term

// What the Overview shows at each level: which targets, in what order, and their cards.

import "core:fmt"
import "core:hash"
import "core:mem"
import "core:slice"
import "core:strings"
import "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import hl "../../../packages/headless"
import keymap "../../../packages/keymap"
import chrome_splits "../../../packages/splits"
import ui "../../core/theme"
import core_terminal "../../../packages/vt"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import snapshot "../../core/render/snapshot"
import tabs_feat "../../features/tabs"

// Overview_Status is a card's pill, least urgent first.
Overview_Status :: enum u8 { None, Exited, Done, Running, Unread, Needs_You, Failed }

@(private = "file")
STATUS_TEXT := [Overview_Status]string{
	.None      = "",
	.Exited    = "exited",
	.Done      = "done",
	.Running   = "running",
	.Unread    = "unread",
	.Needs_You = "needs you",
	.Failed    = "failed",
}

@(private = "file")
WHOLE_PICTURE :: [4]f32{0, 0, 1, 1}

// Item is a target on its way to a card; higher ranks come first.
@(private = "file")
Item :: struct {
	target: Overview_Target,
	rank:   u64,
}

// Catppuccin Mocha colours that src/core/theme has no token for.
@(private = "file")
CRUST :: [3]u8{0x11, 0x11, 0x1B}
@(private = "file")
BASE :: gui.Color(0x1E1E2EFF)
@(private = "file")
SURFACE_1 :: gui.Color(0x45475AFF)
@(private = "file")
SURFACE_2 :: gui.Color(0x585B70FF)
@(private = "file")
OVERLAY_0 :: gui.Color(0x6C7086FF)
@(private = "file")
OVERLAY_1 :: gui.Color(0x7F849CFF)
@(private = "file")
OVERLAY_2 :: gui.Color(0x9399B2FF)
@(private = "file")
SUBTEXT_1 :: gui.Color(0xBAC2DEFF)

@(private = "file")
BAR_ALPHA :: u8(0xF0) // 0.94
@(private = "file")
GROUP_TINT_ALPHA :: u8(0x24) // 0.14
@(private = "file")
BACKGROUND_TINT_ALPHA :: u8(0x1F) // 0.12

// Popups are smaller: 5 columns at 1200 pixels, where the other lists have 4.
@(private = "file")
POPUP_CARD_MIN_W :: f32(200)
@(private = "file")
POPUP_ROW_H :: f32(196)

// The name on the badge of the background sessions, as a card and as a breadcrumb.
@(private = "file")
BACKGROUND_BADGE :: "BACKGROUND"

// overview_theme maps the active Chrome_Palette onto gui_widgets.Overview_Theme.
overview_theme :: proc(level := Overview_Level.Groups) -> gui_widgets.Overview_Theme {
	return term_overview_theme(term_palette(), level)
}

// overview_top_bar_bg goes behind Term's top bar, so that it looks like a part of the
// Overview below it. Without an alpha the bar has no background.
overview_top_bar_bg :: proc(o: ^Overview_State) -> [4]f32 {
	return ui.rgb_f32(term_palette().window_bg_rgb) if overview_is_shown(o) else {}
}

@(private = "file")
_color :: proc(c: [4]f32, alpha: u8 = 255) -> gui.Color {
	channel :: proc(v: f32) -> u8 { return u8(clamp(v, 0, 1) * 255 + 0.5) }
	return gui.rgba(channel(c.r), channel(c.g), channel(c.b), alpha)
}

@(private = "file")
_with_alpha :: proc(c: gui.Color, alpha: u8) -> gui.Color {
	return c & ~gui.Color(0xFF) | gui.Color(alpha)
}

overview_status_text :: proc(s: Overview_Status) -> string {
	return STATUS_TEXT[s]
}

overview_status_color :: proc(s: Overview_Status) -> gui.Color {
	p := term_palette()
	switch s {
	case .None, .Exited:    return term_color(p.text_muted) if p.scheme == .Light else OVERLAY_2
	case .Done:             return term_color(p.success)
	case .Running, .Unread: return term_color(p.accent)
	case .Needs_You:        return term_color(p.warning)
	case .Failed:           return term_color(p.danger)
	}
	return 0
}

overview_tab_status :: proc(facts: Tab_Facts) -> Overview_Status {
	switch {
	case facts.status == .Failed:  return .Failed
	case facts.blocked:            return .Needs_You
	case facts.unread > 0:         return .Unread
	case facts.status == .Running: return .Running
	case facts.status == .Done:    return .Done
	}
	return .None
}

// overview_waiting: how urgently a tab waits for the person, .None when it does not. The
// active tab never waits: it is on screen.
overview_waiting :: proc(app: ^Term_App, tab_idx: int) -> Overview_Status {
	return overview_tab_waiting(&app.tabs_mgr, &app.mux, tab_idx)
}

// overview_tab_waiting is overview_waiting for callers that have no app.
overview_tab_waiting :: proc(tabs: ^tabs_feat.Tabs_Manager, mux: ^mux_feat.Multiplexer, tab_idx: int) -> Overview_Status {
	if tab_idx < 0 || tab_idx >= len(tabs.entries) || tab_idx == tabs.active_idx do return .None
	status := overview_tab_status(app_tab_facts(&tabs.entries[tab_idx], mux))
	return status if status >= .Unread else .None
}

// overview_session_status is the status of one pane's session, by the rules for a tab.
overview_session_status :: proc(sess: ^sess_feat.Terminal_Session) -> Overview_Status {
	facts := app_pane_facts(sess)
	unread := sess.notify_unread
	if max(u32) - unread < sess.dropped_unread do unread = max(u32)
	else do unread += sess.dropped_unread
	return overview_tab_status({status = tabs_feat.group_status_of(facts), blocked = facts.blocked, unread = unread})
}

// overview_detached_status maps a background session's state to an Overview_Status.
overview_detached_status :: proc(e: ^sess_feat.Detached_Session_Entry) -> Overview_Status {
	if e == nil do return .None
	switch e.state {
	case .Blocked:       return .Needs_You
	case .Running:       return .Running
	case .Exit:          return .Exited
	case .Idle, .Prompt: return .Done if e.attention else .None
	}
	return .None
}

// _session_rank: attention first, then Blocked, Running, Idle, Prompt, Exit.
@(private = "file")
_session_rank :: proc(e: ^sess_feat.Detached_Session_Entry) -> (rank: u64) {
	switch e.state {
	case .Blocked: rank = 5
	case .Running: rank = 4
	case .Idle:    rank = 3
	case .Prompt:  rank = 2
	case .Exit:    rank = 1
	}
	ATTENTION :: 10
	return rank + (ATTENTION if e.attention else 0)
}

overview_session_label :: proc(e: ^sess_feat.Detached_Session_Entry) -> string {
	if title := sess_feat.registry_text(&e.title); title != "" do return title
	if process := sess_feat.registry_text(&e.process); process != "" do return process
	return "shell"
}

// overview_popups counts the popups of a tab, and appends them to out unless it is nil.
overview_popups :: proc(app: ^Term_App, tab: ^tabs_feat.Tab_Entry, out: ^[dynamic]Overview_Target) -> (count: int) {
	count = tab_popups(&app.mux, tab, nil)
	if out == nil do return count
	start := len(out)
	resize(out, start + count)
	return tab_popups(&app.mux, tab, out[start:])
}

// tab_popups counts the popups of a tab, and writes as many to out as fit: the visible ones its
// programs made, then its popup sessions, which are surface 0 of their own pane.
tab_popups :: proc(mux: ^mux_feat.Multiplexer, tab: ^tabs_feat.Tab_Entry, out: []Overview_Target) -> (count: int) {
	if mux == nil || tab == nil do return 0
	if tab.split_tree == nil {
		_pane_popups(mux, tab.id, tab.active_pane_id, out, &count)
	} else {
		_node_popups(mux, tab.id, tab.split_tree, out, &count)
	}
	for &p in mux.panes {
		if !mux_feat.pane_is_popup_session(&p) || p.popup.tab_id != tab.id || p.session == nil do continue
		if count < len(out) do out[count] = {kind = .Popup, tab_id = tab.id, pane_id = p.id}
		count += 1
	}
	return count
}

@(private = "file")
_node_popups :: proc(mux: ^mux_feat.Multiplexer, tab_id: u32, node: ^chrome_splits.Split_Node, out: []Overview_Target, count: ^int) {
	if node == nil do return
	if node.kind == .Leaf {
		_pane_popups(mux, tab_id, node.pane_id, out, count)
		return
	}
	_node_popups(mux, tab_id, node.left, out, count)
	_node_popups(mux, tab_id, node.right, out, count)
}

@(private = "file")
_pane_popups :: proc(mux: ^mux_feat.Multiplexer, tab_id, pane_id: u32, out: []Overview_Target, count: ^int) {
	p := mux_feat.multiplexer_get_pane(mux, pane_id)
	if p == nil || p.session == nil || p.surface_id != 0 do return
	for &surface in p.session.term.surfaces {
		if surface.kind != .Popup || !surface.visible do continue
		if count^ < len(out) do out[count^] = {kind = .Popup, tab_id = tab_id, pane_id = pane_id, surface_id = surface.id}
		count^ += 1
	}
}

// popup_label is the name of popup surface_id of p's session on its card and chip; it points into
// the surface, or into p for a popup session.
popup_label :: proc(p: ^mux_feat.Pane_Entry, surface_id: u16) -> string {
	title := mux_feat.pane_popup_title(p) if surface_id == 0 else core_terminal.terminal_surface_title(core_terminal.terminal_surface_find(&p.session.term, surface_id))
	return title if title != "" else "Popup"
}

// ----------------------------------------------------------------------------
// Targets
// ----------------------------------------------------------------------------

@(private = "file")
_items_make :: proc(app: ^Term_App, place: ^Overview_Place, items: ^[dynamic]Item) {
	tm := &app.tabs_mgr
	switch place.level {
	case .Groups:
		for &group in tm.groups {
			rank: u64
			for &tab, i in tm.entries do if tab.group_id == group.id do rank = max(rank, tabs_feat.tabs_manager_use_order(tm, i))
			append(items, Item{{kind = .Group, group_id = group.id}, rank})
		}
		for &tab, i in tm.entries {
			if tabs_feat.tabs_manager_find_group(tm, tab.group_id) != nil do continue
			append(items, Item{{kind = .Tab, tab_id = tab.id}, tabs_feat.tabs_manager_use_order(tm, i)})
		}
	case .Tabs:
		for &tab, i in tm.entries {
			if place.group_id != 0 && tab.group_id != place.group_id do continue
			append(items, Item{{kind = .Tab, tab_id = tab.id}, tabs_feat.tabs_manager_use_order(tm, i)})
		}
	case .Popups:
		popups := make([dynamic]Overview_Target, context.temp_allocator)
		if idx := tabs_feat.tabs_manager_tab_index(tm, place.tab_id); idx >= 0 do overview_popups(app, &tm.entries[idx], &popups)
		for popup in popups do append(items, Item{popup, 0})
	case .Background:
		for &e in app.session_reg.entries {
			append(items, Item{{kind = .Session, session_id = e.id, peer = e.peer}, _session_rank(&e)})
		}
	case .Waiting:
		for &tab, i in tm.entries {
			if status := overview_waiting(app, i); status != .None {
				append(items, Item{{kind = .Tab, tab_id = tab.id}, u64(status)})
			}
		}
	}
	// Keep .Groups and .Tabs in tab-bar order so Overview matches the top bar;
	// only urgency/status views (.Background, .Waiting) sort by rank.
	if place.level != .Groups && place.level != .Tabs {
		slice.stable_sort_by(items[:], _item_before)
	}

	// These two stay last, whatever was used when.
	#partial switch place.level {
	case .Groups:
		if len(app.session_reg.entries) > 0 do append(items, Item{target = {kind = .Background}})
		if len(app.overview.filter) == 0 do append(items, Item{target = {kind = .New_Group}})
	case .Tabs:
		if len(app.overview.filter) == 0 do append(items, Item{target = {kind = .New_Tab}})
	}
}

// _item_before: equal ranks keep their order, except sessions: this machine's before
// peers' (by name), then by id.
@(private = "file")
_item_before :: proc(a, b: Item) -> bool {
	if a.rank != b.rank do return a.rank > b.rank
	if a.target.kind != .Session || b.target.kind != .Session do return false
	a_peer, b_peer := a.target.peer, b.target.peer
	pa, pb := sess_feat.registry_text(&a_peer), sess_feat.registry_text(&b_peer)
	if pa != pb do return pa < pb
	return a.target.session_id < b.target.session_id
}

// _card_id is stable while the target exists: gui keeps a card's state by it.
@(private)
_card_id :: proc(target: ^Overview_Target) -> u64 {
	KIND_SHIFT :: 56
	PEER_SHIFT :: 32
	id: u64
	switch target.kind {
	case .None, .Background, .New_Tab, .New_Group:
	case .Group: id = u64(target.group_id)
	case .Tab:   id = u64(target.tab_id)
	case .Popup: id = u64(target.pane_id) << 16 | u64(target.surface_id)
	case .Session:
		id = u64(target.session_id)
		if target.peer.len > 0 {
			id |= (hash.fnv64a(target.peer.buf[:target.peer.len]) & (1 << (KIND_SHIFT - PEER_SHIFT) - 1)) << PEER_SHIFT
		}
	}
	return u64(target.kind) << KIND_SHIFT | id
}

// ----------------------------------------------------------------------------
// Cards
// ----------------------------------------------------------------------------

// overview_cards_make fills o.targets, o.cards and o.props for the open place. Their strings
// are in context.temp_allocator, which app_overview_sync makes the Overview's own arena.
overview_cards_make :: proc(app: ^Term_App) {
	o := &app.overview
	clear(&o.targets)
	clear(&o.cards)

	place := overview_place(o)
	items := make([dynamic]Item, context.temp_allocator)
	_items_make(app, place, &items)

	query := overview_query(o)
	for &item in items {
		card, exists := _card_make(app, &item.target, place)
		details := card.subtitle if card.subtitle != "" else card.caption
		if !exists || command_center_score(query, card.title, details) == 0 do continue
		append(&o.cards, card)
		append(&o.targets, item.target)
	}
	o.props.cards = o.cards[:]
	can_drag := len(o.filter) == 0 && (place.level == .Groups || place.level == .Tabs)
	for &c, i in o.cards {
		t := o.targets[i]
		c.draggable = can_drag && (t.kind == .Tab || t.kind == .Group)
		c.accepts_drop = can_drag && place.level == .Groups && t.kind == .Group
		c.selectable = overview_is_item(t.kind)
		c.checked = o.multi_select && overview_is_checked(o, c.id)
		c.has_menu = c.selectable
	}
	_prune_selected(o)
	o.props.multi_select = o.multi_select
	o.props.rename_id = _card_id(&o.rename_target) if o.rename_target.kind != .None else 0
	o.props.rename_buf = &o.rename_buf if o.rename_target.kind != .None else nil
	o.props.label_click_waits = o.rename_target.kind == .None
	_labels_make(app, place)
}

// _prune_selected drops the ids whose card is gone, or filtered out.
@(private = "file")
_prune_selected :: proc(o: ^Overview_State) {
	#reverse for id, i in o.selected_ids {
		found := false
		for &card in o.cards do if card.id == id do found = true
		if !found do unordered_remove(&o.selected_ids, i)
	}
}

@(private = "file")
_card_make :: proc(app: ^Term_App, target: ^Overview_Target, place: ^Overview_Place) -> (card: gui_widgets.Overview_Card, exists: bool) {
	card.id = _card_id(target)
	switch target.kind {
	case .None:       return card, false
	case .Group:      exists = _group_card(app, target.group_id, &card)
	case .Tab:        exists = _tab_card(app, target.tab_id, place, &card)
	case .Popup:      exists = _popup_card(app, target, &card)
	case .Session:    exists = _session_card(app, target, &card)
	case .Background: exists = _background_card(app, &card)
	case .New_Tab:
		buf: [64]u8
		card.title = "New Tab"
		card.caption = strings.clone(_action_label(app, .Tab_New, buf[:]), context.temp_allocator)
		card.is_action_card = true
		exists = true
	case .New_Group:
		card.title = "New Group"
		card.is_action_card = true
		exists = true
	}
	return card, exists
}

@(private = "file")
_set_status :: proc(card: ^gui_widgets.Overview_Card, status: Overview_Status) {
	card.status_text = STATUS_TEXT[status]
	card.status_color = overview_status_color(status)
}

@(private = "file")
_count_text :: proc(n: int, one, many: string) -> string {
	return fmt.tprintf("%d %s", n, one if n == 1 else many)
}

// _add_picture gives card the last picture of a tab, if it has one.
@(private = "file")
_add_picture :: proc(app: ^Term_App, tab_id: u32, card: ^gui_widgets.Overview_Card) -> bool {
	picture := snapshot.snapshot_get(&app.composer.snapshots, snapshot.Snapshot_Key(tab_id))
	if picture == nil || picture.height == 0 || card.image_count >= len(card.images) do return false
	card.images[card.image_count] = overview_image_ref(picture)
	card.image_aspects[card.image_count] = f32(picture.width) / f32(picture.height)
	card.image_count += 1
	return true
}

// _add_blank_tile stands for something that has no picture.
@(private = "file")
_add_blank_tile :: proc(card: ^gui_widgets.Overview_Card) {
	card.image_count = min(card.image_count + 1, len(card.images))
}

@(private = "file")
_group_card :: proc(app: ^Term_App, group_id: u32, card: ^gui_widgets.Overview_Card) -> bool {
	tm := &app.tabs_mgr
	group := tabs_feat.tabs_manager_find_group(tm, group_id)
	if group == nil do return false

	members := make([dynamic]Item, context.temp_allocator)
	status := Overview_Status.None
	for &tab, i in tm.entries {
		if tab.group_id != group_id do continue
		append(&members, Item{{kind = .Tab, tab_id = tab.id}, tabs_feat.tabs_manager_use_order(tm, i)})
		status = max(status, overview_tab_status(app_tab_facts(&tab, &app.mux)))
	}
	slice.stable_sort_by(members[:], _item_before)
	for member in members do if !_add_picture(app, member.target.tab_id, card) do _add_blank_tile(card)

	card.title = _badge_name(tabs_feat.group_name(group))
	card.title_in_badge = true
	card.badge_color = _color(group.color)
	card.preview_tint = _with_alpha(card.badge_color, GROUP_TINT_ALPHA)
	card.caption = _count_text(len(members), "tab", "tabs")
	card.closable = true
	_set_status(card, status)
	return true
}

@(private = "file")
_tab_card :: proc(app: ^Term_App, tab_id: u32, place: ^Overview_Place, card: ^gui_widgets.Overview_Card) -> bool {
	tm := &app.tabs_mgr
	idx := tabs_feat.tabs_manager_tab_index(tm, tab_id)
	if idx < 0 do return false
	tab := &tm.entries[idx]
	facts := app_tab_facts(tab, &app.mux)

	card.title = strings.clone(tab_peer_display_title(tm, &app.mux, &app.clients, idx), context.temp_allocator)
	if p := mux_feat.multiplexer_get_pane(&app.mux, facts.first_pane_id); p != nil && p.session != nil {
		_set_avatar(card, program_avatar(&app.gui.icons, p.session))
		cwd_buf: [1024]u8
		process_buf: [128]u8
		folder := hl.folder_name(hl.session_current_cwd(p.session, cwd_buf[:]), app.overview.home)
		process := hl.clean_process_name(hl.session_foreground_process(p.session, process_buf[:]))
		card.subtitle = _join(folder, process)
	}
	if facts.pane_count > 1 do card.meta = _count_text(facts.pane_count, "pane", "panes")
	// A list of tabs from several groups says which group each is of.
	if group := tabs_feat.tabs_manager_find_group(tm, tab.group_id); group != nil && place.group_id == 0 {
		card.badge = _badge_name(tabs_feat.group_name(group))
		card.badge_color = _color(group.color)
	}
	if popups := overview_popups(app, tab, nil); popups > 0 do card.sub_label = _count_text(popups, "popup", "popups")
	card.closable = true
	_ = _add_picture(app, tab_id, card)
	_set_status(card, overview_tab_status(facts))
	return true
}

@(private = "file")
_popup_card :: proc(app: ^Term_App, target: ^Overview_Target, card: ^gui_widgets.Overview_Card) -> bool {
	p := mux_feat.multiplexer_get_pane(&app.mux, target.pane_id)
	if p == nil || p.session == nil do return false
	if !mux_feat.pane_is_popup_session(p) && core_terminal.terminal_surface_find(&p.session.term, target.surface_id) == nil do return false
	card.title = strings.clone(popup_label(p, target.surface_id), context.temp_allocator)
	_set_avatar(card, popup_avatar(&app.gui.icons, p, target.surface_id))
	card.closable = true
	return true
}

@(private = "file")
_set_avatar :: proc(card: ^gui_widgets.Overview_Card, avatar: Program_Avatar) {
	card.icon, card.icon_letter = avatar.image, avatar.tile
}

@(private = "file")
_session_card :: proc(app: ^Term_App, target: ^Overview_Target, card: ^gui_widgets.Overview_Card) -> bool {
	peer := sess_feat.registry_text(&target.peer)
	e := sess_feat.session_registry_find(&app.session_reg, target.session_id, peer)
	if e == nil do return false
	card.title = strings.clone(overview_session_label(e), context.temp_allocator)
	_set_avatar(card, program_avatar_detached(&app.gui.icons, e))
	folder := hl.folder_name(sess_feat.registry_text(&e.cwd), app.overview.home)
	where_it_runs := _join(fmt.tprintf("peer %s", peer) if peer != "" else "", folder)
	card.caption = _join(where_it_runs, _run_time(e.elapsed_s))
	card.closable = peer == "" // a peer's program is not ended from here
	_set_status(card, overview_detached_status(e))
	return true
}

@(private = "file")
_background_card :: proc(app: ^Term_App, card: ^gui_widgets.Overview_Card) -> bool {
	entries := app.session_reg.entries[:]
	if len(entries) == 0 do return false
	status := Overview_Status.None
	for &e in entries do status = max(status, overview_detached_status(&e))
	for _ in entries do _add_blank_tile(card)
	card.title = BACKGROUND_BADGE
	card.title_in_badge = true
	bg_badge := term_color(term_palette().text_muted if term_palette().scheme == .Light else u32(OVERLAY_2))
	card.badge_color = bg_badge
	card.preview_tint = _with_alpha(bg_badge, BACKGROUND_TINT_ALPHA)
	card.caption = _count_text(len(entries), "session", "sessions")
	_set_status(card, status)
	return true
}

// _badge_name is a group's name as its badges show it, the identity pill's included.
@(private = "file")
_badge_name :: proc(name: string) -> string {
	return strings.to_upper(name, context.temp_allocator)
}

// _join always returns text of the arena: a and b may point into a caller's buffer.
@(private = "file")
_join :: proc(a, b: string) -> string {
	if a == "" || b == "" do return strings.clone(a if a != "" else b, context.temp_allocator)
	return fmt.tprintf("%s · %s", a, b)
}

@(private = "file")
_run_time :: proc(seconds: u32) -> string {
	MINUTE :: 60
	HOUR :: 60 * MINUTE
	DAY :: 24 * HOUR
	switch {
	case seconds < MINUTE: return fmt.tprintf("age %ds", seconds)
	case seconds < HOUR:   return fmt.tprintf("age %dm", seconds / MINUTE)
	case seconds < DAY:    return fmt.tprintf("age %dh", seconds / HOUR)
	}
	return fmt.tprintf("age %dd", seconds / DAY)
}

@(private = "file")
_action_label :: proc(app: ^Term_App, action: Action_Id, buf: []u8) -> string {
	return term_action_label(&app.km, action, {keymap.ROOT}, TERM_HOST_PLATFORM, buf)
}

// ----------------------------------------------------------------------------
// Labels
// ----------------------------------------------------------------------------

// _place_name is how a breadcrumb or "Back to …" names a place.
@(private = "file")
_place_name :: proc(app: ^Term_App, place: ^Overview_Place) -> string {
	switch place.level {
	case .Groups:     return "Groups"
	case .Background: return "Background Sessions"
	case .Waiting:    return "Waiting Tabs"
	case .Tabs:
		group := tabs_feat.tabs_manager_find_group(&app.tabs_mgr, place.group_id)
		return strings.clone(tabs_feat.group_name(group), context.temp_allocator) if group != nil else "All Tabs"
	case .Popups:
		idx := tabs_feat.tabs_manager_tab_index(&app.tabs_mgr, place.tab_id)
		return strings.clone(tab_peer_display_title(&app.tabs_mgr, &app.mux, &app.clients, idx), context.temp_allocator)
	}
	return ""
}

// _crumb names a place in the breadcrumb: groups and the background sessions by their badge.
@(private = "file")
_crumb :: proc(app: ^Term_App, place: ^Overview_Place) -> gui_widgets.Overview_Crumb {
	#partial switch place.level {
	case .Background:
		return {BACKGROUND_BADGE, term_color(term_palette().text_muted if term_palette().scheme == .Light else u32(OVERLAY_2))}
	case .Tabs:
		if group := tabs_feat.tabs_manager_find_group(&app.tabs_mgr, place.group_id); group != nil {
			return {_badge_name(tabs_feat.group_name(group)), _color(group.color)}
		}
	}
	return {label = _place_name(app, place)}
}

@(private = "file")
ENTER_KEY :: "↵"
@(private = "file")
ESC_KEY :: "esc"

@(private = "file")
CLOSE_LABELS := [Overview_Level]string{
	.Groups     = "Close Group List",
	.Tabs       = "Close Tab List",
	.Popups     = "Close Popup List",
	.Background = "Close Background Sessions",
	.Waiting    = "Close Waiting List",
}

@(private = "file")
_hints_make :: proc(app: ^Term_App, o: ^Overview_State, level: Overview_Level) {
	o.props.hints = nil
	if o.rename_target.kind != .None {
		o.hints[0] = {"Save", ENTER_KEY}
		o.props.hints = o.hints[:1]
		return
	}
	if len(o.cards) == 0 && !o.multi_select do return
	buf: [64]u8
	actions_key := strings.clone(_overview_actions_key(app, buf[:]), context.temp_allocator)
	if o.multi_select {
		o.hints = {{label = fmt.tprintf("%d selected", len(o.selected_ids))}, {"Actions", actions_key}}
		o.props.hints = o.hints[:]
		return
	}
	o.hints = {{"Peek" if level == .Background else "Open", ENTER_KEY}, {"Actions", actions_key}}
	o.props.hints = o.hints[:]
}

@(private = "file")
_labels_make :: proc(app: ^Term_App, place: ^Overview_Place) {
	o := &app.overview
	p := &o.props

	crumbs := 0
	if o.depth > 1 {
		for i in overview_first_crumb(o) ..< o.depth {
			o.crumbs[crumbs] = _crumb(app, &o.stack[i])
			crumbs += 1
		}
	} else if place.level == .Tabs && place.group_id == 0 {
		// Provide a direct one-click breadcrumb back to Overview root (Group List).
		o.crumbs[0] = {label = "Groups"}
		o.crumbs[1] = {label = "All Tabs"}
		crumbs = 2
	}
	p.breadcrumbs = o.crumbs[:crumbs]
	p.theme = overview_theme(place.level)

	// The label says where Esc goes: rename -> multi-select -> filter -> level -> close.
	p.esc.key = ESC_KEY
	switch {
	case o.rename_target.kind != .None: p.esc.label = "Cancel"
	case o.multi_select:                p.esc.label = "Done"
	case len(o.filter) > 0:             p.esc.label = "Clear Filter"
	case o.depth > 1:                   p.esc.label = fmt.tprintf("Back to %s", _place_name(app, &o.stack[o.depth - 2]))
	case place.level == .Groups && len(app.tabs_mgr.groups) == 0:
		p.esc.label = "Close Overview"
	case:                               p.esc.label = CLOSE_LABELS[place.level]
	}
	_hints_make(app, o, place.level)

	switch place.level {
	case .Groups:
		p.filter_placeholder = "Filter groups and tabs"
	case .Tabs:
		p.filter_placeholder = fmt.tprintf("Filter tabs in %s", _place_name(app, place)) if place.group_id != 0 else "Filter tabs"
	case .Popups:
		p.filter_placeholder = fmt.tprintf("Filter popups in %s", _place_name(app, place)) if o.depth > 1 else "Filter popups"
	case .Background:
		p.filter_placeholder = "Filter background sessions"
	case .Waiting:
		p.filter_placeholder = "Filter waiting tabs"
	}
	_empty_labels_make(app, place)
}

@(private = "file")
_empty_labels_make :: proc(app: ^Term_App, place: ^Overview_Place) {
	o := &app.overview
	p := &o.props
	p.empty_title, p.empty_primary = "", {}
	if len(o.cards) > 0 do return

	what: string
	switch place.level {
	case .Groups:     what = "groups" if len(app.tabs_mgr.groups) > 0 else "tabs"
	case .Tabs:       what = fmt.tprintf("tabs in %s", _place_name(app, place)) if place.group_id != 0 else "tabs"
	case .Popups:     what = fmt.tprintf("popups in %s", _place_name(app, place))
	case .Background: what = "background sessions"
	case .Waiting:    what = "waiting tabs"
	}
	if len(o.filter) > 0 {
		p.empty_title = fmt.tprintf("No %s match “%s”.", what, string(o.filter[:]))
		if place.level == .Groups || (place.level == .Tabs && place.group_id != 0) do p.empty_primary = {"Search All Groups", ENTER_KEY}
		return
	}
	p.empty_title = fmt.tprintf("No %s.", what)
	if place.level != .Background do return
	buf: [64]u8
	if label := _action_label(app, .Tab_Detach, buf[:]); label != "" {
		p.empty_title = fmt.tprintf("No background sessions. Keep Running in Background (%s) moves the focused pane here.", label)
	}
}

// ----------------------------------------------------------------------------
// Pictures and change
// ----------------------------------------------------------------------------

// overview_image_ref names a tab's picture to gui: a new capture is a new version.
overview_image_ref :: proc(picture: ^snapshot.Snapshot) -> gui.Image_Ref {
	return {key = u64(picture.key), version = u32(picture.stamp), uv = WHOLE_PICTURE}
}

// overview_content_hash covers what the widget draws from o, so equal hashes need no frame.
overview_content_hash :: proc(o: ^Overview_State) -> u64 {
	h := _mix(0, u64(o.selected))
	for &card in o.cards {
		h = _mix(h, card.id)
		h = _mix(h, program_avatar_hash({image = card.icon, tile = card.icon_letter}))
		for text in ([?]string{card.title, card.caption, card.subtitle, card.meta, card.badge, card.status_text, card.sub_label}) do h = _mix_text(h, text)
		h = _mix(h, u64(card.badge_color) << 32 | u64(card.status_color)) // preview_tint follows badge_color
		for image in card.images[:card.image_count] do h = _mix(_mix(h, image.key), u64(image.version))
		h = _mix(h, u64(card.closable) | u64(card.checked) << 1)
	}
	p := &o.props
	h = _mix(h, u64(p.multi_select))
	for crumb in p.breadcrumbs do h = _mix(_mix_text(h, crumb.label), u64(crumb.badge_color))
	for hint in p.hints do h = _mix_text(h, hint.label)
	for text in ([?]string{p.esc.label, p.filter_placeholder, p.empty_title, p.empty_primary.label}) do h = _mix_text(h, text)
	return _mix(h, u64(transmute(u32)p.top_inset))
}

@(private = "file")
_mix :: proc(h, v: u64) -> u64 {
	v := v
	return hash.fnv64a(mem.ptr_to_bytes(&v), h)
}

// The length keeps "ab" + "c" apart from "a" + "bc".
@(private = "file")
_mix_text :: proc(h: u64, text: string) -> u64 {
	return hash.fnv64a(transmute([]u8)text, _mix(h, u64(len(text))))
}
