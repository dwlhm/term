package term

// Popup sessions (`term popup new`): a session shown in a floating pane of one tab. The pane is the
// session's own (surface 0), so input, scrollback and size work as in a tiled pane; its frame,
// chip and Overview card are those of the popups programs make (OSC 8400). It is on screen only
// with its tab.

import chrome_splits "../../../packages/splits"
import mux_feat "../../features/multiplexer"
import tabs_feat "../../features/tabs"
import damage "../../../packages/vt/damage"

// app_open_popup_session makes pane_id, which is in no tab yet, a popup of the active tab and
// focuses it.
app_open_popup_session :: proc(app: ^Term_App, pane_id: u32, title: string) -> bool {
	_, tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	if tab == nil do return false
	back := app_tab_tiled_pane(app, tab)
	if !mux_feat.multiplexer_make_popup_session(&app.mux, pane_id, tab.id, _cut_utf8(title, mux_feat.POPUP_TITLE_MAX)) do return false
	p := mux_feat.multiplexer_get_pane(&app.mux, pane_id)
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
	if chrome_splits.split_tree_find_leaf(tab.split_tree, tab.active_pane_id) != nil do return tab.active_pane_id
	if p := mux_feat.multiplexer_get_pane(&app.mux, tab.active_pane_id); p != nil {
		back := p.popup.return_pane_id
		if !mux_feat.pane_is_popup_session(p) {
			root := mux_feat.multiplexer_find_surface_pane(&app.mux, p.session, 0)
			back = root.id if root != nil else 0
		}
		if chrome_splits.split_tree_find_leaf(tab.split_tree, back) != nil do return back
	}
	leaf := chrome_splits.split_tree_first_leaf(tab.split_tree)
	return leaf.pane_id if leaf != nil else 0
}
