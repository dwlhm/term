package term

// Popup sessions (`term popup new`): a session shown in a floating pane of one tab. The pane is the
// session's own (surface 0), so input, scrollback and size work as in a tiled pane; its frame,
// chip and Overview card are those of the popups programs make (OSC 8400). It is on screen only
// with its tab.

import hl "../../../packages/headless"
import gui_widgets "../../../packages/gui/widgets"
import pipeline "../../../packages/composer/pipeline"
import scheduler "../../../packages/composer/scheduler"
import chrome_splits "../../../packages/splits"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import tabs_feat "../../features/tabs"
import damage "../../../packages/vt/damage"

POPUP_CASCADE_STEP :: f32(28)

// app_open_popup_session makes pane_id, which is in no tab yet, a popup of the active tab and
// focuses it. Cascades position when other popups are already visible on the tab so they never
// stack identically.
app_open_popup_session :: proc(app: ^Term_App, pane_id: u32, title: string) -> bool {
	_, tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	if tab == nil do return false
	back := app_tab_tiled_pane(app, tab)
	// Count already-visible popups on this tab before adding the new one.
	existing_visible := 0
	for &ep in app.mux.panes {
		if !ep.is_floating || ep.is_minimized || ep.id == pane_id do continue
		if mux_feat.pane_is_popup_session(&ep) && ep.popup.tab_id == tab.id {
			existing_visible += 1
		}
	}
	if !mux_feat.multiplexer_make_popup_session(&app.mux, pane_id, tab.id, _cut_utf8(title, mux_feat.POPUP_TITLE_MAX)) do return false
	p := mux_feat.multiplexer_get_pane(&app.mux, pane_id)
	p.popup.return_pane_id = back
	if existing_visible > 0 && app.layout.screen_w > 0 && app.layout.screen_h > 0 {
		area := layout_compute_content_area(&app.layout)
		base := popup_session_rect(area, app.layout.metrics)
		scale := max(f32(1.0), app.layout.metrics.scale)
		step := f32((existing_visible % 6)) * POPUP_CASCADE_STEP
		// Offset relative to content_area origin in logical px; _popup_fit_place clamps inside area.
		p.placed = [2]f32{
			(base[0] - area[0]) / scale + step,
			(base[1] - area[1]) / scale + step,
		}
	}
	// Reset popup opacity spring to 1.0 and pre-sync popup layer so the first popup appears
	// atomically with zero 1-frame flicker or fade-from-0.5 flash.
	app.gui.popup_opacity_anim.opacity = 1.0
	app.gui.popup_opacity_anim.vel = 0
	app.gui.popup_opacity_anim.has_init = true
	app.gui.popup_opacity_anim.has_time = false
	_focus_tab_pane(app, tab, pane_id)
	_ = app_sync_layout_and_winsize(app, false)
	composer_view_sync_popup(&app.composer, true)
	pipeline.composer_pipeline_mark_dirty(&app.composer.pipe, TERMINAL_LAYER_ID)
	scheduler.scheduler_mark_damage(&app.composer.sched, TERMINAL_LAYER_ID)
	pipeline.composer_pipeline_mark_dirty(&app.composer.pipe, POPUP_LAYER_ID)
	scheduler.scheduler_mark_damage(&app.composer.sched, POPUP_LAYER_ID)
	damage.damage_mark_all(&p.session.term.damage)
	app_mark_chrome_dirty(app)
	return true
}

// app_toggle_popup_maximize toggles a floating popup between filling the content
// area (below its header pill) and its previous size/position.
app_toggle_popup_maximize :: proc(app: ^Term_App, pane_id: u32) {
	if app == nil || pane_id == 0 do return
	p := mux_feat.multiplexer_get_pane(&app.mux, pane_id)
	if p == nil || !p.is_floating || p.is_minimized do return

	if p.popup_maximized {
		p.placed = p.popup_restore_placed
		p.sized = p.popup_restore_sized
		p.popup_maximized = false
		p.popup_restore_placed = nil
		p.popup_restore_sized = nil
	} else {
		p.popup_restore_placed = p.placed
		p.popup_restore_sized = p.sized
		area := layout_compute_content_area(&app.layout)
		scale := max(f32(1.0), app.layout.metrics.scale)
		pill_h := gui_widgets.PANEL_PILL_RISE
		margin := POPUP_MARGIN
		max_w := max(POPUP_MIN_SIZE.x, area[2] / scale - 2.0 * margin)
		max_h := max(POPUP_MIN_SIZE.y, area[3] / scale - pill_h - 2.0 * margin)
		p.placed = [2]f32{margin, pill_h + margin}
		p.sized = [2]f32{max_w, max_h}
		p.popup_maximized = true
	}
	_ = app_sync_layout_and_winsize(app, false)
	if p.session != nil {
		if _, d, _ := sess_feat.session_pane_parts(p.session, p.surface_id); d != nil {
			damage.damage_mark_all(d)
		}
	}
	app_mark_chrome_dirty(app)
}

// app_open_popup_for_pane spawns a new shell popup in the active tab (9a/9n hover button).
// When pane_id is focused first (if valid), the new shell inherits its working directory.
app_open_popup_for_pane :: proc(app: ^Term_App, pane_id: u32) -> bool {
	if app == nil do return false
	if p := mux_feat.multiplexer_get_pane(&app.mux, pane_id); p != nil && !p.is_floating {
		mux_feat.multiplexer_focus_pane(&app.mux, pane_id)
	}
	new_pane_id, ok := app_spawn_terminal_pane(app)
	if !ok do return false
	if !app_open_popup_session(app, new_pane_id, "Shell") {
		_ = mux_feat.multiplexer_close_pane(&app.mux, new_pane_id, true)
		return false
	}
	return true
}

// app_change_pane_to_popup detaches a tiled pane from the active tab's split tree and turns it
// into a popup session of the same tab (9a/9n hover button). Returns false if it is the tab's
// only tiled pane (a tab keeps at least one tiled pane) or not a tiled main-surface pane.
app_change_pane_to_popup :: proc(app: ^Term_App, pane_id: u32) -> bool {
	if app == nil || pane_id == 0 do return false
	_, tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	if tab == nil || tab.split_tree == nil || tab.split_tree.kind == .Leaf do return false
	if chrome_splits.split_tree_find_leaf(tab.split_tree, pane_id) == nil do return false
	p := mux_feat.multiplexer_get_pane(&app.mux, pane_id)
	if p == nil || p.session == nil || p.is_floating || p.surface_id != 0 do return false

	title_buf: [ZOOM_NAME_BYTES]u8
	title := hl.clean_process_name(hl.session_foreground_process(p.session, title_buf[:]))
	if len(title) == 0 do title = "Shell"

	_ = chrome_splits.split_tree_remove_pane(&tab.split_tree, pane_id, app.tabs_mgr.allocator)
	if app.mux.zoomed_pane_id == pane_id do app.mux.zoomed_pane_id = 0

	back := tab.active_pane_id
	if back == pane_id || chrome_splits.split_tree_find_leaf(tab.split_tree, back) == nil {
		first := chrome_splits.split_tree_first_leaf(tab.split_tree)
		back = first.pane_id if first != nil else 0
	}
	if !mux_feat.multiplexer_make_popup_session(&app.mux, pane_id, tab.id, _cut_utf8(title, mux_feat.POPUP_TITLE_MAX)) do return false
	p = mux_feat.multiplexer_get_pane(&app.mux, pane_id)
	p.popup.return_pane_id = back
	_focus_tab_pane(app, tab, pane_id)
	_ = app_sync_layout_and_winsize(app, false)
	damage.damage_mark_all(&p.session.term.damage)
	app_mark_chrome_dirty(app)
	return true
}

// app_close_popup_session removes the popup and gives its focus back to its tab. kill: its
// program ends, else it keeps running in the background.
app_close_popup_session :: proc(app: ^Term_App, pane_id: u32, kill: bool) {
	p := mux_feat.multiplexer_get_pane(&app.mux, pane_id)
	if !mux_feat.pane_is_popup_session(p) do return
	_popup_yield_focus(app, p)
	terminal_view_release_pane(&app.term_view, pane_id)
	_ = mux_feat.multiplexer_close_pane(&app.mux, pane_id, kill)
	_ = app_sync_layout_and_winsize(app, false)
	app_mark_chrome_dirty(app)
}

// app_drop_tab_popups removes the popup sessions of a tab that is about to close.
app_drop_tab_popups :: proc(app: ^Term_App, tab_id: u32, kill: bool) {
	if tab_id == 0 do return
	for i := len(app.mux.panes) - 1; i >= 0; i -= 1 {
		if app.mux.panes[i].popup.tab_id != tab_id do continue
		id := app.mux.panes[i].id
		terminal_view_release_pane(&app.term_view, id)
		_ = mux_feat.multiplexer_close_pane(&app.mux, id, kill)
	}
}

// app_tab_tiled_pane is the pane of tab's split tree that has the focus, or gets it back from a
// popup; 0 for a tab without panes.
app_tab_tiled_pane :: proc(app: ^Term_App, tab: ^tabs_feat.Tab_Entry) -> u32 {
	return tab_tiled_pane(&app.mux, tab)
}

// tab_tiled_pane is app_tab_tiled_pane for a caller that has only the multiplexer.
tab_tiled_pane :: proc(mux: ^mux_feat.Multiplexer, tab: ^tabs_feat.Tab_Entry) -> u32 {
	if chrome_splits.split_tree_find_leaf(tab.split_tree, tab.active_pane_id) != nil do return tab.active_pane_id
	if p := mux_feat.multiplexer_get_pane(mux, tab.active_pane_id); p != nil {
		back := p.popup.return_pane_id
		if !mux_feat.pane_is_popup_session(p) {
			root := mux_feat.multiplexer_find_surface_pane(mux, p.session, 0)
			back = root.id if root != nil else 0
		}
		if chrome_splits.split_tree_find_leaf(tab.split_tree, back) != nil do return back
	}
	leaf := chrome_splits.split_tree_first_leaf(tab.split_tree)
	return leaf.pane_id if leaf != nil else 0
}
