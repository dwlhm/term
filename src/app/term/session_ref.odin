package term

// Session references: the id another shell or an agent needs to reach a session this window
// shows, and the context-menu items that copy it.

import "core:fmt"
import "core:strings"
import plat_win "../../platform/window"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import client_feat "../../features/session_client"
import tabs_feat "../../features/tabs"

// Session_Ref names a session as termctl does. id 0 = no session.
Session_Ref :: struct {
	id:   u32,
	peer: string, // "" = this machine
}

// Context-menu tags of session_ref_menu_items, clear of the tags of the menus that hold them.
SESSION_REF_TAG_COPY_ID :: 50
SESSION_REF_TAG_COPY_READ :: 51

// session_ref_of is the reference of sess; its peer points into clients.
session_ref_of :: proc(clients: ^client_feat.Client_Set, sess: ^sess_feat.Terminal_Session) -> (ref: Session_Ref) {
	if clients == nil || sess == nil do return {}
	ref.id, ref.peer = client_feat.client_set_session(clients, sess)
	return ref
}

// tab_session is the session in the pane of tab that has the focus or gets it back; nil without one.
tab_session :: proc(mux: ^mux_feat.Multiplexer, tab: ^tabs_feat.Tab_Entry) -> ^sess_feat.Terminal_Session {
	if mux == nil || tab == nil do return nil
	p := mux_feat.multiplexer_get_pane(mux, tab_tiled_pane(mux, tab))
	return p.session if p != nil else nil
}

// session_ref_read_command is the command that prints the session's screen (temp allocator).
session_ref_read_command :: proc(ref: Session_Ref) -> string {
	if ref.peer != "" do return fmt.tprintf("termctl --peer %s %d read", ref.peer, ref.id)
	return fmt.tprintf("termctl %d read", ref.id)
}

// session_ref_menu_items are the two copy items for a context menu, disabled without a session.
session_ref_menu_items :: proc(ref: Session_Ref) -> [2]plat_win.Platform_Menu_Item {
	known := ref.id != 0
	return {
		{title = fmt.tprintf("Copy Session ID (%d)", ref.id) if known else "Copy Session ID", enabled = known, action_tag = SESSION_REF_TAG_COPY_ID},
		{title = "Copy Read Command for Agent", enabled = known, action_tag = SESSION_REF_TAG_COPY_READ},
	}
}

// session_ref_menu_ref keeps ref valid while a menu is open: its peer's client can close meanwhile.
session_ref_menu_ref :: proc(ref: Session_Ref) -> Session_Ref {
	return {id = ref.id, peer = strings.clone(ref.peer, context.temp_allocator)}
}

// app_session_ref_menu_dispatch runs the chosen copy item; false for any other tag.
app_session_ref_menu_dispatch :: proc(app: ^Term_App, ref: Session_Ref, tag: int) -> bool {
	if ref.id == 0 do return false
	switch tag {
	case SESSION_REF_TAG_COPY_ID:
		_ = clipboard_set_text(&app.clipboard, fmt.tprintf("%d", ref.id))
	case SESSION_REF_TAG_COPY_READ:
		_ = clipboard_set_text(&app.clipboard, session_ref_read_command(ref))
	case:
		return false
	}
	return true
}
