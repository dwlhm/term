package term

// Popup sessions (`term popup …`) served over Term.app's control socket (app path). A popup is
// named by the id of the session it shows, like a pane.

import "core:encoding/json"
import "core:fmt"
import "core:strings"

import ctrl_feat "../../features/control"
import client_feat "../../features/session_client"
import mux_feat "../../features/multiplexer"
import tabs_feat "../../features/tabs"

@(private = "file")
POPUP_TITLE_FALLBACK :: "Shell"

// Popup_Json: one row of what `popup ls --json` answers.
Popup_Json :: struct {
	id:        u32, // its session
	title:     string,
	tab:       u32,
	minimized: bool,
	focused:   bool,
}

// control_op_popup_new shows session_id, or a new shell (0), in a popup of the active tab; the
// answer is the tab's id.
control_op_popup_new :: proc(app: ^Term_App, title: string, session_id: u32, b: ^strings.Builder) -> bool {
	app_peek_close(app) // a peeked session is in no tab, and the popup takes the focus
	if len(app.tabs_mgr.entries) == 0 do _ = app_spawn_default_tab(app)
	_, tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	if tab == nil {
		ctrl_feat.control_write_err(b, .Internal, "there is no tab to open the popup in")
		return false
	}
	if session_id > 0 && control_shown_pane(app, session_id) != nil {
		ctrl_feat.control_write_err(b, .Bad_Request, fmt.tprintf("session %d is already shown: focus it instead", session_id))
		return false
	}
	pane_id, _, ok := _control_prepare_pane(app, session_id, "", b)
	if !ok do return false
	if !app_open_popup_session(app, pane_id, title if title != "" else POPUP_TITLE_FALLBACK) {
		_ = mux_feat.multiplexer_close_pane(&app.mux, pane_id, session_id == 0)
		ctrl_feat.control_write_err(b, .Internal, "cannot open the popup")
		return false
	}
	ctrl_feat.control_write_ok(b)
	fmt.sbprintf(b, "%d\n", tab.id)
	return true
}

control_op_popup_ls :: proc(app: ^Term_App, as_json: bool, b: ^strings.Builder) -> bool {
	rows := make([dynamic]Popup_Json, context.temp_allocator)
	for &p in app.mux.panes {
		if !mux_feat.pane_is_popup_session(&p) || p.session == nil do continue
		id, _ := client_feat.client_set_session(&app.clients, p.session)
		append(&rows, Popup_Json{
			id = id, title = mux_feat.pane_popup_title(&p), tab = p.popup.tab_id,
			minimized = p.is_minimized, focused = p.id == app.mux.focused_pane_id,
		})
	}
	if as_json {
		data, err := json.marshal(rows[:], allocator = context.temp_allocator)
		if err != nil {
			ctrl_feat.control_write_err(b, .Internal, "cannot write the popups as JSON")
			return false
		}
		ctrl_feat.control_write_ok(b)
		fmt.sbprintf(b, "%s\n", string(data))
		return false
	}
	ctrl_feat.control_write_ok(b)
	fmt.sbprintf(b, "ID\tTITLE\tTAB\tSTATE\n")
	for row in rows {
		state := "focused" if row.focused else ("minimized" if row.minimized else "open")
		fmt.sbprintf(b, "%d\t%s\t%d\t%s\n", row.id, row.title, row.tab, state)
	}
	return false
}

// control_op_popup_close ends the program of a popup, as the popup's own close button does.
control_op_popup_close :: proc(app: ^Term_App, session_id: u32, b: ^strings.Builder) -> bool {
	p := control_shown_pane(app, session_id)
	if !mux_feat.pane_is_popup_session(p) {
		ctrl_feat.control_write_err(b, .Not_Found, fmt.tprintf("no popup with id %d", session_id))
		return false
	}
	app_close_popup_session(app, p.id, true)
	ctrl_feat.control_write_ok(b)
	return true
}
