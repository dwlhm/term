package term

// G-L5: a remote guest's layout is confined to its one named group. The
// principal is the group's key; the group keeps its key when it is renamed.
// Requests are processed one at a time on the app's UI thread, so each guard
// and the mutation it protects are a single serialized step.

import "core:strings"

import ctrl_feat "../../features/control"
import tabs_feat "../../features/tabs"

CONTROL_GUEST_FORBIDDEN :: "a remote guest may use only its own group"

control_guest_verb_allowed :: proc(verb: ctrl_feat.Control_Verb) -> bool {
	#partial switch verb {
	case .Group_New, .Group_Ls, .Group_Rename, .Group_Close,
	     .Tab_New, .Tab_Close, .Tab_Rename, .Tab_Move:
		return true
	case:
		return false
	}
}

control_guest_group :: proc(app: ^Term_App, principal: string) -> ^tabs_feat.Tab_Group {
	if app == nil || len(principal) == 0 do return nil
	for &g in app.tabs_mgr.groups {
		if g.origin == .Named && tabs_feat.group_key(&g) == principal do return &g
	}
	return nil
}

control_guest_guard_group :: proc(app: ^Term_App, principal: string, gid: u32, gname: string, b: ^strings.Builder) -> (g: ^tabs_feat.Tab_Group, ok: bool) {
	g = control_guest_group(app, principal)
	if g == nil {
		ctrl_feat.control_write_err(b, .Forbidden, CONTROL_GUEST_FORBIDDEN)
		return nil, false
	}
	if gid > 0 || len(gname) > 0 {
		if gtarget := control_find_group(app, gid, gname); gtarget == nil {
			ctrl_feat.control_write_err(b, .Not_Found, "no such group")
			return nil, false
		} else if gtarget.id != g.id {
			ctrl_feat.control_write_err(b, .Forbidden, CONTROL_GUEST_FORBIDDEN)
			return nil, false
		}
	}
	return g, true
}

// control_guest_tab_index resolves a guest's tab and refuses tabs in another
// group. tab_id 0 means the active tab, matching the owner's tab verbs.
control_guest_tab_index :: proc(app: ^Term_App, principal: string, tab_id: u32, b: ^strings.Builder) -> (idx: int, ok: bool) {
	g := control_guest_group(app, principal)
	if g == nil {
		ctrl_feat.control_write_err(b, .Forbidden, CONTROL_GUEST_FORBIDDEN)
		return -1, false
	}
	idx = -1
	if tab_id > 0 {
		for &tab, i in app.tabs_mgr.entries {
			if tab.id == tab_id {
				idx = i
				break
			}
		}
	} else {
		idx, _ = tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	}
	if idx < 0 || idx >= len(app.tabs_mgr.entries) {
		ctrl_feat.control_write_err(b, .Not_Found, "no such tab")
		return -1, false
	}
	if app.tabs_mgr.entries[idx].group_id != g.id {
		ctrl_feat.control_write_err(b, .Forbidden, CONTROL_GUEST_FORBIDDEN)
		return -1, false
	}
	return idx, true
}

control_guest_tab_in_group :: proc(app: ^Term_App, principal: string, tab_id: u32, b: ^strings.Builder) -> bool {
	_, ok := control_guest_tab_index(app, principal, tab_id, b)
	return ok
}
