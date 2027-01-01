package term

import "core:fmt"
import "core:strings"
import gui "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import chrome_splits "../../../packages/splits"
import sess_feat "../../features/session"
import mux_feat "../../features/multiplexer"
import tabs_feat "../../features/tabs"

// quit_candidate_avatar is the picture of session_id, in a pane or in the background.
quit_candidate_avatar :: proc(session_id: u32, mux: ^mux_feat.Multiplexer, icons: ^Program_Icon_Store, reg: ^sess_feat.Session_Registry) -> Program_Avatar {
	if session_id == 0 do return {}
	if mux != nil {
		for &pane in mux.panes {
			if pane.session != nil && pane.session.term.session_id == session_id do return program_avatar(icons, pane.session)
		}
	}
	if e := sess_feat.session_registry_find(reg, session_id, ""); e != nil do return program_avatar_detached(icons, e)
	return {}
}

quit_dialog_props :: proc(
	d: ^Quit_Dialog_State,
	cands: []Quit_Candidate,
	rows_buf: ^[APP_QUIT_MAX]gui_widgets.Dialog_Row,
	btns_buf: ^[3]gui_widgets.Dialog_Button,
	sub_buf: ^[256]u8,
	primary_buf: ^[48]u8,
	title := "Quit Term?",
	action := "Quit",
	kind := End_Kind.Quit,
	mux: ^mux_feat.Multiplexer = nil,
	icons: ^Program_Icon_Store = nil,
	extra_panes := 0,
	extra_popups := 0,
	bg_running := 0,
	reg: ^sess_feat.Session_Registry = nil,
) -> (props: gui_widgets.Dialog_Props, ok: bool) {
	if d == nil || rows_buf == nil || btns_buf == nil || sub_buf == nil || primary_buf == nil || !modal_anim_shown(d.anim) {
		return {}, false
	}
	n := min(len(cands), APP_QUIT_MAX)
	kept_count := 0
	for i in 0 ..< n {
		c := &cands[i]
		if c.keep do kept_count += 1
		row_title := sess_feat.registry_text(&c.title)
		avatar := quit_candidate_avatar(c.id, mux, icons, reg)
		rows_buf[i] = gui_widgets.Dialog_Row{
			title            = row_title if len(row_title) > 0 else "program",
			icon             = avatar.image,
			icon_letter      = avatar.tile,
			subtitle         = sess_feat.registry_text(&c.detail),
			selected         = (i == d.selected),
			has_toggle       = kind != .Kill_Session,
			toggle_on        = c.keep,
			toggle_on_label  = "Keep",
			toggle_off_label = "Kill",
		}
	}

	// Primary action label & tone reflects exact per-row Keep/Kill choices so there is no
	// ambiguity between row toggles and the confirmation button.
	all_kept := kind != .Kill_Session && n > 0 && kept_count == n
	primary_kind: gui_widgets.Dialog_Button_Kind = .Primary if all_kept else .Danger
	primary_label := action
	if kind == .Kill_Session && n > 1 {
		primary_label = fmt.bprintf(primary_buf[:], "Kill %d", n)
	} else if kind != .Kill_Session {
		if all_kept {
			primary_label = fmt.bprintf(primary_buf[:], "Keep & %s", action)
		} else if kept_count == 0 && n > 0 {
			primary_label = fmt.bprintf(primary_buf[:], "Kill & %s", action)
		} else if kept_count > 0 && kept_count < n {
			primary_label = fmt.bprintf(primary_buf[:], "Kill %d, Keep %d", n - kept_count, kept_count)
		}
	}

	btn_count := 0
	// Only show the "Keep All in Background" shortcut when at least one row is set to Kill;
	// when every row is already Keep, the primary button ("Keep & Close"/"Keep & Quit") does it.
	if kind != .Kill_Session && !all_kept {
		keep_lbl := "Keep All in Background" if n > 1 else "Keep in Background"
		btns_buf[btn_count] = {id = u64(Quit_Button.Keep_All), label = keep_lbl, kind = .Ghost}
		btn_count += 1
	}
	btns_buf[btn_count] = {id = u64(Quit_Button.Cancel), label = "Cancel", keycap = "esc", kind = .Secondary}
	btn_count += 1
	primary_id := u64(Quit_Button.Kill_All) if kind == .Kill_Session else u64(Quit_Button.Quit)
	btns_buf[btn_count] = {id = primary_id, label = primary_label, keycap = "↵", kind = primary_kind}
	btn_count += 1

	b := strings.builder_from_bytes(sub_buf[:])
	if kind == .Kill_Session {
		if n <= 1 {
			strings.write_string(&b, "It runs without a tab. Killing it ends its program.")
		} else {
			fmt.sbprintf(&b, "%d sessions run without a tab. Killing them ends their programs.", n)
		}
	} else {
		if kind == .Close_Tabs && (extra_panes > 1 || extra_popups > 0) {
			if extra_panes > 1 && extra_popups > 0 {
				fmt.sbprintf(&b, "Closes %d panes and %d %s. ", extra_panes, extra_popups, "popup" if extra_popups == 1 else "popups")
			} else if extra_panes > 1 {
				fmt.sbprintf(&b, "Closes %d panes. ", extra_panes)
			} else {
				fmt.sbprintf(&b, "Closes tab and %d %s. ", extra_popups, "popup" if extra_popups == 1 else "popups")
			}
		}
		if n == 1 {
			strings.write_string(&b, "1 program running (Keep leaves it in background).")
		} else {
			fmt.sbprintf(&b, "%d programs running (Keep leaves them in background).", n)
		}
		if kind == .Quit && bg_running > 0 {
			fmt.sbprintf(&b, " %d background %s stays running.", bg_running, "session" if bg_running == 1 else "sessions")
		}
	}
	sub := strings.to_string(b)

	theme := term_dialog_theme(term_palette())
	if kind != .Kill_Session do theme.width = 480
	return gui_widgets.Dialog_Props{
		title            = title,
		body_text        = sub,
		rows             = rows_buf[:n],
		rows_interactive = kind != .Kill_Session,
		buttons          = btns_buf[:btn_count],
		opacity          = modal_anim_opacity(d.anim),
		offset_y         = modal_anim_offset_y(d.anim),
		non_interactive  = !d.anim.visible,
		theme            = theme,
	}, true
}

@(private = "file")
_count_split_leaves :: proc(node: ^chrome_splits.Split_Node) -> int {
	if node == nil do return 0
	if node.kind == .Leaf do return 1
	return _count_split_leaves(node.left) + _count_split_leaves(node.right)
}

@(private = "file")
_quit_scope_counts :: proc(quit: ^App_Quit_State, tabs: ^tabs_feat.Tabs_Manager, mux: ^mux_feat.Multiplexer, reg: ^sess_feat.Session_Registry) -> (panes, popups, bg_running: int) {
	if quit == nil do return
	if quit.kind == .Close_Tabs && tabs != nil && mux != nil {
		for id in quit.tab_ids[:quit.tab_n] {
			idx := tabs_feat.tabs_manager_tab_index(tabs, id)
			if idx < 0 do continue
			tab := &tabs.entries[idx]
			panes += _count_split_leaves(tab.split_tree)
			tbuf: [POPUP_CHIPS_CAP]Overview_Target
			popups += tab_popups(mux, tab, tbuf[:])
		}
	}
	if quit.kind == .Quit && reg != nil {
		for &e in reg.entries {
			if e.state != .Exit do bg_running += 1
		}
	}
	return
}

gui_quit_dialog_build :: proc(
	ui: ^gui.Ui,
	quit: ^App_Quit_State,
	mux: ^mux_feat.Multiplexer = nil,
	icons: ^Program_Icon_Store = nil,
	tabs: ^tabs_feat.Tabs_Manager = nil,
	reg: ^sess_feat.Session_Registry = nil,
) -> (res: gui_widgets.Dialog_Result, shown: bool) {
	if ui == nil || quit == nil || !modal_anim_shown(quit.dialog.anim) do return {}, false
	rows_buf: [APP_QUIT_MAX]gui_widgets.Dialog_Row
	btns_buf: [3]gui_widgets.Dialog_Button
	sub_buf: [256]u8
	primary_buf: [48]u8
	title, action := end_dialog_words(quit)
	panes, popups, bg_running := _quit_scope_counts(quit, tabs, mux, reg)
	props, ok := quit_dialog_props(&quit.dialog, quit.candidates[:quit.count], &rows_buf, &btns_buf, &sub_buf, &primary_buf, title, action, quit.kind, mux, icons, panes, popups, bg_running, reg)
	if !ok do return {}, false
	return gui_widgets.dialog(ui, props, key = 1), true
}
