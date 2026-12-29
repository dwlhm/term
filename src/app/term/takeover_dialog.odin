package term

// Taking a session back from the program that holds its lease: a
// confirmation, then MSG_V_TAKEOVER on the pane's link. The automation stops
// at once; what the person typed while it held the session is dropped.
// ↵ takes over · esc cancels.

import "core:time"
import "vendor:sdl3"
import gui "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import client_feat "../../features/session_client"

Takeover_Button :: enum u8 { Cancel, Take_Over }

TAKEOVER_BUTTON_LABELS := [Takeover_Button]string{.Cancel = "Cancel", .Take_Over = "Take over"}

Takeover_Dialog_State :: struct {
	anim:       Modal_Anim,
	session_id: u32,
	peer_buf:   [client_feat.CLIENT_PEER_MAX]u8, // the session's peer ("" = this machine's core)
	peer_len:   int,
	owner_buf:  [64]u8,
	owner_len:  int,
}

// app_takeover_open asks to take a session back: the focused pane's, else
// the one an automation holds in the active tab. With none, the focused pane
// says so for a moment.
app_takeover_open :: proc(app: ^Term_App) {
	p := _controlled_pane(app)
	if p == nil {
		if f := mux_feat.multiplexer_get_focused_pane(&app.mux); f != nil && f.session != nil {
			app.automation_notice = {f.session, time.tick_add(time.tick_now(), AUTOMATION_HELD_NOTICE), .None}
		}
		return
	}
	owner, _ := sess_feat.session_controller(p.session)
	d := &app.takeover
	id, peer := client_feat.client_set_session(&app.clients, p.session)
	d^ = {session_id = id}
	d.peer_len = copy(d.peer_buf[:], peer)
	d.owner_len = copy(d.owner_buf[:], owner)
	modal_anim_open(&d.anim)
}

// _controlled_pane: the focused pane when an automation holds it, else the
// first pane of the active tab that one holds.
@(private = "file")
_controlled_pane :: proc(app: ^Term_App) -> ^mux_feat.Pane_Entry {
	held :: proc(p: ^mux_feat.Pane_Entry) -> bool {
		owner, _ := sess_feat.session_controller(p.session)
		return p.session != nil && len(owner) > 0
	}
	if f := mux_feat.multiplexer_get_focused_pane(&app.mux); f != nil && held(f) do return f
	active := app.tabs_mgr.active_idx
	for &p in app.mux.panes do if held(&p) && app_tab_of_pane(app, p.id) == active do return &p
	return nil
}

takeover_dialog_handle_key :: proc(app: ^Term_App, key: sdl3.Keycode) -> bool {
	if !app.takeover.anim.visible do return false
	switch key {
	case sdl3.K_ESCAPE:                   modal_anim_close(&app.takeover.anim)
	case sdl3.K_RETURN, sdl3.K_KP_ENTER: _take_over(app)
	}
	return true // modal: typing never reaches a pane
}

takeover_dialog_apply_result :: proc(app: ^Term_App, res: gui_widgets.Dialog_Result) {
	d := &app.takeover
	if !d.anim.visible do return
	if res.esc_pressed {
		modal_anim_close(&d.anim)
		return
	}
	if res.clicked {
		if Takeover_Button(res.button_id) == .Take_Over do _take_over(app)
		else if Takeover_Button(res.button_id) == .Cancel do modal_anim_close(&d.anim)
	}
}

@(private = "file")
_take_over :: proc(app: ^Term_App) {
	t := &app.takeover
	if sess := app_shown_session(app, t.session_id, string(t.peer_buf[:t.peer_len])); sess != nil {
		if c := client_feat.client_set_owner(&app.clients, sess); c != nil do client_feat.client_takeover(c, sess)
	}
	modal_anim_close(&app.takeover.anim)
}

takeover_dialog_props :: proc(
	d: ^Takeover_Dialog_State,
	btns_buf: ^[len(Takeover_Button)]gui_widgets.Dialog_Button,
	hints_buf: ^[2]gui_widgets.Dialog_Hint,
) -> (props: gui_widgets.Dialog_Props, ok: bool) {
	if d == nil || btns_buf == nil || hints_buf == nil || !modal_anim_shown(d.anim) do return {}, false
	btns_buf^ = {
		Takeover_Button.Cancel    = {id = u64(Takeover_Button.Cancel), label = TAKEOVER_BUTTON_LABELS[.Cancel], keycap = "esc", kind = .Secondary},
		Takeover_Button.Take_Over = {id = u64(Takeover_Button.Take_Over), label = TAKEOVER_BUTTON_LABELS[.Take_Over], keycap = "↵", kind = .Danger},
	}
	hints_buf^ = {}
	return gui_widgets.Dialog_Props{
		title           = "Take this session back?",
		highlight_text  = string(d.owner_buf[:d.owner_len]),
		body_text       = "The program below is controlling this session. Taking it back stops it.",
		buttons         = btns_buf[:],
		opacity         = modal_anim_opacity(d.anim),
		offset_y        = modal_anim_offset_y(d.anim),
		non_interactive = !d.anim.visible,
		theme           = term_dialog_theme(term_palette()),
	}, true
}

gui_takeover_dialog_build :: proc(ui: ^gui.Ui, d: ^Takeover_Dialog_State) -> (res: gui_widgets.Dialog_Result, shown: bool) {
	if ui == nil || d == nil || !modal_anim_shown(d.anim) do return {}, false
	btns_buf: [len(Takeover_Button)]gui_widgets.Dialog_Button
	hints_buf: [2]gui_widgets.Dialog_Hint
	props, ok := takeover_dialog_props(d, &btns_buf, &hints_buf)
	if !ok do return {}, false
	return gui_widgets.dialog(ui, props, key = 2), true
}
