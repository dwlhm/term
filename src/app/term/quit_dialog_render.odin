package term

import "core:fmt"
import gui "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import sess_feat "../../features/session"
import mux_feat "../../features/multiplexer"

quit_candidate_icon :: proc(session_id: u32, mux: ^mux_feat.Multiplexer, icons: ^Program_Icon_Store) -> gui.Image_Ref {
	if session_id == 0 || mux == nil || icons == nil do return {}
	for &pane in mux.panes {
		if pane.session == nil || pane.session.term.session_id != session_id do continue
		return program_icon_ref(icons, pane.session)
	}
	return {}
}

quit_dialog_props :: proc(
	d: ^Quit_Dialog_State,
	cands: []Quit_Candidate,
	rows_buf: ^[APP_QUIT_MAX]gui_widgets.Dialog_Row,
	btns_buf: ^[3]gui_widgets.Dialog_Button,
	sub_buf: ^[160]u8,
	primary_buf: ^[48]u8,
	title := "Quit Term?",
	action := "Quit",
	kind := End_Kind.Quit,
	mux: ^mux_feat.Multiplexer = nil,
	icons: ^Program_Icon_Store = nil,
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
		rows_buf[i] = gui_widgets.Dialog_Row{
			title            = row_title if len(row_title) > 0 else "program",
			icon             = quit_candidate_icon(c.id, mux, icons),
			subtitle         = sess_feat.registry_text(&c.detail),
			selected         = (i == d.selected),
			has_toggle       = kind != .Kill_Session,
			toggle_on        = c.keep,
			toggle_on_label  = "Keep",
			toggle_off_label = "Kill",
		}
	}

	// Primary action label & tone follows 9m (FocusKillConfirm.dc.html):
	// all kept -> blue primary; any killed -> red danger; mixed -> "Kill X, Keep Y".
	all_kept := kind != .Kill_Session && n > 0 && kept_count == n
	primary_kind: gui_widgets.Dialog_Button_Kind = .Primary if all_kept else .Danger
	primary_label := action
	if kind != .Kill_Session && kept_count > 0 && kept_count < n {
		primary_label = fmt.bprintf(primary_buf[:], "Kill %d, Keep %d", n - kept_count, kept_count)
	}

	btn_count := 0
	if kind != .Kill_Session {
		keep_lbl := "Keep All in Background" if n > 1 else "Keep in Background"
		btns_buf[btn_count] = {id = u64(Quit_Button.Keep_All), label = keep_lbl, kind = .Ghost}
		btn_count += 1
	}
	btns_buf[btn_count] = {id = u64(Quit_Button.Cancel), label = "Cancel", keycap = "esc", kind = .Secondary}
	btn_count += 1
	primary_id := u64(Quit_Button.Kill_All) if kind == .Kill_Session else u64(Quit_Button.Quit)
	btns_buf[btn_count] = {id = primary_id, label = primary_label, keycap = "↵", kind = primary_kind}
	btn_count += 1

	sub: string
	if kind == .Kill_Session {
		sub = "It runs without a tab. Killing it ends its program."
	} else if n == 1 {
		sub = "1 program is still running."
	} else {
		sub = fmt.bprintf(sub_buf[:], "%d programs are still running.", n)
	}

	return gui_widgets.Dialog_Props{
		title            = title,
		body_text        = sub,
		rows             = rows_buf[:n],
		rows_interactive = kind != .Kill_Session,
		buttons          = btns_buf[:btn_count],
		opacity          = modal_anim_opacity(d.anim),
		offset_y         = modal_anim_offset_y(d.anim),
		non_interactive  = !d.anim.visible,
		theme            = term_dialog_theme(term_palette()),
	}, true
}

gui_quit_dialog_build :: proc(ui: ^gui.Ui, quit: ^App_Quit_State, mux: ^mux_feat.Multiplexer = nil, icons: ^Program_Icon_Store = nil) -> (res: gui_widgets.Dialog_Result, shown: bool) {
	if ui == nil || quit == nil || !modal_anim_shown(quit.dialog.anim) do return {}, false
	rows_buf: [APP_QUIT_MAX]gui_widgets.Dialog_Row
	btns_buf: [3]gui_widgets.Dialog_Button
	sub_buf: [160]u8
	primary_buf: [48]u8
	title, action := end_dialog_words(quit)
	props, ok := quit_dialog_props(&quit.dialog, quit.candidates[:quit.count], &rows_buf, &btns_buf, &sub_buf, &primary_buf, title, action, quit.kind, mux, icons)
	if !ok do return {}, false
	return gui_widgets.dialog(ui, props, key = 1), true
}
