package term

// Taking a session back from the program that holds its lease: a
// confirmation, then MSG_V_TAKEOVER on the pane's link. The automation stops
// at once; what the person typed while it held the session is dropped.
// ↵ takes over · esc cancels.

import "core:time"
import "vendor:sdl3"
import ui "../../../packages/ui"
import comp "../../../packages/ui/components"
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

takeover_dialog_handle_click :: proc(app: ^Term_App, mx, my: f32) -> bool {
	d := &app.takeover
	if !d.anim.visible do return false
	hit, ok := ui.ui_scene_hit_test(&app.chrome_view.scene, mx, my)
	if ok && hit.kind == .Modal_Button {
		if Takeover_Button(hit.index) == .Take_Over do _take_over(app)
		else if Takeover_Button(hit.index) == .Cancel do modal_anim_close(&d.anim)
	}
	return true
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
	layout: ^Layout_State,
	hints_buf: ^[2][2]string,
) -> (props: comp.Confirm_Dialog_Props, ok: bool) {
	if d == nil || layout == nil || !modal_anim_shown(d.anim) do return {}, false
	hints_buf^ = {{"esc", "Cancel"}, {"↵", "Take over"}}
	return comp.Confirm_Dialog_Props{
		screen_w       = layout.screen_w,
		screen_h       = layout.screen_h,
		scale          = max(1.0, layout.metrics.scale),
		anim           = d.anim,
		title          = "Take this session back?",
		highlight_text = string(d.owner_buf[:d.owner_len]),
		body_text      = "drives it. Taking it back stops that automation.",
		cancel_label   = TAKEOVER_BUTTON_LABELS[.Cancel],
		confirm_label  = TAKEOVER_BUTTON_LABELS[.Take_Over],
		confirm_kind   = .Danger,
		hints          = hints_buf[:],
		measure        = metrics_text_measure(&layout.metrics),
	}, true
}
