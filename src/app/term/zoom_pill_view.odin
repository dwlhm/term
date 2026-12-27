package term

// What the Zoom Pill (chrome-on-demand 9n) says about the active tab: how many panes it has,
// and which hidden one needs the person most.

import "../../../packages/gui"
import hl "../../../packages/headless"
import chrome_splits "../../../packages/splits"
import mux_feat "../../features/multiplexer"
import tabs_feat "../../features/tabs"

ZOOM_NAME_BYTES :: 128

Zoom_Pill_View :: struct {
	pane:       gui.Layout_Rect, // of the zoomed pane, logical pixels
	pane_count: int,
	hidden:     Maybe(Zoom_Pill_Hidden),
}

// zoom_pill_view: ok while a pane of the active tab hides others. The hidden pane's name is in
// name_buf.
zoom_pill_view :: proc(
	tabs: ^tabs_feat.Tabs_Manager,
	mux: ^mux_feat.Multiplexer,
	density: f32,
	name_buf: ^[ZOOM_NAME_BYTES]u8,
) -> (view: Zoom_Pill_View, ok: bool) {
	_, tab := tabs_feat.tabs_manager_get_active(tabs)
	if tab == nil || !split_tree_zoomed(tab.split_tree, mux) do return {}, false
	view.pane_count = app_tab_facts(tab, mux).pane_count
	if view.pane_count < 2 do return {}, false

	zoomed := mux_feat.multiplexer_get_pane(mux, mux.zoomed_pane_id)
	inv := 1 / max(density, 1)
	view.pane = {zoomed.rect[0] * inv, zoomed.rect[1] * inv, zoomed.rect[2] * inv, zoomed.rect[3] * inv}

	urgent: ^mux_feat.Pane_Entry
	status: Overview_Status
	_most_urgent_hidden(tab.split_tree, mux, zoomed, &urgent, &status)
	if urgent != nil {
		view.hidden = Zoom_Pill_Hidden {
			pane_id      = urgent.id,
			name         = hl.clean_process_name(hl.session_foreground_process(urgent.session, name_buf[:])),
			status_label = overview_status_text(status),
			status_color = overview_status_color(status),
		}
	}
	return view, true
}

// _most_urgent_hidden finds the pane that failed or needs the person, the first one of equals.
// A status is a session's, so a surface of the session that is on screen hides nothing.
@(private = "file")
_most_urgent_hidden :: proc(
	node: ^chrome_splits.Split_Node,
	mux: ^mux_feat.Multiplexer,
	zoomed: ^mux_feat.Pane_Entry,
	urgent: ^^mux_feat.Pane_Entry,
	status: ^Overview_Status,
) {
	if node == nil do return
	if node.kind != .Leaf {
		_most_urgent_hidden(node.left, mux, zoomed, urgent, status)
		_most_urgent_hidden(node.right, mux, zoomed, urgent, status)
		return
	}
	pane := mux_feat.multiplexer_get_pane(mux, node.pane_id)
	if pane == nil || pane.session == nil || pane.session == zoomed.session || pane.surface_id != 0 do return
	s := overview_session_status(pane.session)
	if s >= .Needs_You && s > status^ do urgent^, status^ = pane, s
}
