package term

// Peek: a background session, live, in a sheet over the Overview. It gets no tab. Closing it
// lets the session go back to the background; Open in Tab keeps it attached and makes a tab
// of its pane.
//
// The sheet is gui (CHROME), the terminal in it is a floating pane drawn above the gui (POPUP),
// so the keys and the pointer inside the terminal skip the gui (gui_host_peek_in_front).
//
// A peek lives only over the open Overview and only while its pane has the focus:
// app_peek_sync ends it when a tab, a dialog flow or a control command moves on.

import "core:fmt"
import "core:math"
import "../../../packages/gui"
import pipeline "../../../packages/composer/pipeline"
import scheduler "../../../packages/composer/scheduler"
import keymap "../../../packages/keymap"
import damage "../../../packages/vt/damage"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import client_feat "../../features/session_client"
import tabs_feat "../../features/tabs"

// Design values, in logical pixels unless they are a share of the window.
PEEK_WIDTH_SHARE  :: f32(0.82)
PEEK_HEIGHT_SHARE :: f32(0.78)
PEEK_MARGIN       :: f32(8) // kept free around the sheet in a small window
PEEK_HEADER_H     :: f32(38)
PEEK_PAD          :: f32(10)

@(private = "file")
PEEK_TITLE_MAX :: 128

// Plain Escape is the peeked program's.
PEEK_CLOSE_CHORD :: keymap.Chord{key = keymap.K_ESCAPE, mods = {.Shift}}

// The shortcuts that act on the peeked terminal, or on the window as a whole.
PEEK_ACTIONS :: bit_set[Action_Id]{
	.Clipboard_Copy, .Clipboard_Paste, .Select_All,
	.Select_Left, .Select_Right, .Select_Up, .Select_Down,
	.Select_Word_Left, .Select_Word_Right, .Select_Line_Start, .Select_Line_End,
	.Scroll_Page_Up, .Scroll_Page_Down, .Scroll_Line_Up, .Scroll_Line_Down,
	.Scroll_To_Top, .Scroll_To_Bottom, .Scroll_Clear,
	.Font_Zoom_In, .Font_Zoom_Out, .Font_Zoom_Reset,
	.Toggle_Fullscreen, .App_Reload_Config, .Settings_Toggle, .Automation_Takeover,
}

Peek_State :: struct {
	active:               bool,
	session_id:           u32,
	peer_buf:             [client_feat.CLIENT_PEER_MAX]u8, // "" = this machine's core
	peer_len:             int,
	title_buf:            [PEEK_TITLE_MAX]u8,
	title_len:            int,
	pane_id:              u32,
	prev_focused_pane_id: u32,
	opened_from_overview: bool, // true when opened from Overview (closing Overview closes Peek); false from Top Bar popover
	pending_close:        bool, // clicked in the last frame, for app_peek_run
	pending_promote:      bool,
}

// Peek_Geometry is in logical pixels of the window.
Peek_Geometry :: struct {
	sheet:   gui.Layout_Rect,
	content: gui.Layout_Rect, // the terminal pane
}

peek_geometry :: proc "contextless" (l: ^Layout_State, density: f32) -> (geo: Peek_Geometry) {
	if l == nil do return
	inv := 1 / max(f32(1), density)
	window_w, window_h := l.screen_w * inv, l.screen_h * inv
	top := PEEK_MARGIN + (0 if layout_bar_auto_hides(l) else l.metrics.top_bar_height * inv)

	w := max(min(math.floor(window_w * PEEK_WIDTH_SHARE), window_w - 2 * PEEK_MARGIN), 0)
	h := max(min(math.floor(window_h * PEEK_HEIGHT_SHARE), window_h - top - PEEK_MARGIN), 0)
	x := math.floor((window_w - w) / 2)
	y := max(math.floor((window_h - h) / 2), top)
	geo.sheet = {x, y, w, h}
	geo.content = {
		x + PEEK_PAD,
		y + PEEK_HEADER_H + PEEK_PAD,
		max(w - 2 * PEEK_PAD, 0),
		max(h - PEEK_HEADER_H - 2 * PEEK_PAD, 0),
	}
	return
}

// peek_input_contains: pos is the terminal's, or that of its scrollbar in the padding beside it.
peek_input_contains :: proc "contextless" (geo: Peek_Geometry, pos: [2]f32) -> bool {
	c := geo.content
	return pos.x >= c.x && pos.x < c.x + c.w + PEEK_PAD && pos.y >= c.y && pos.y < c.y + c.h
}

// _pane_rect is the terminal's rect in physical pixels.
@(private = "file")
_pane_rect :: proc(app: ^Term_App) -> [4]f32 {
	density := max(f32(1), app.gui.density)
	c := peek_geometry(&app.layout, density).content
	return [4]f32{c.x, c.y, c.w, c.h} * density
}

@(private = "file")
_peer :: proc(p: ^Peek_State) -> string {return string(p.peer_buf[:p.peer_len])}

@(private = "file")
_title :: proc(p: ^Peek_State) -> string {return string(p.title_buf[:p.title_len])}

// peek_session_ref names the session being peeked at; its peer points into p.
peek_session_ref :: proc(p: ^Peek_State) -> Session_Ref {
	return {id = p.session_id, peer = _peer(p)} if p.active else {}
}

// app_peek_shows: session id of peer is the one being peeked at.
app_peek_shows :: proc(app: ^Term_App, id: u32, peer: string) -> bool {
	return app.peek.active && id != 0 && app.peek.session_id == id && _peer(&app.peek) == peer
}

// ----------------------------------------------------------------------------
// Opening and closing
// ----------------------------------------------------------------------------

// app_peek_open shows background session id of peer over the Overview. False when it ended,
// its core cannot be reached, or Term is asking what to end.
app_peek_open :: proc(app: ^Term_App, id: u32, peer: string) -> bool {
	if app == nil || app.quit.phase != .Idle do return false
	next := Peek_State{active = true, session_id = id}
	next.peer_len = copy(next.peer_buf[:], peer) // peer may be a view into the peek closed below
	app_peek_close(app)

	entry := sess_feat.session_registry_find(&app.session_reg, id, _peer(&next))
	if entry == nil do return false
	label := overview_session_label(entry)
	if next.peer_len > 0 do label = fmt.tprintf("%s: %s", _peer(&next), label)
	next.title_len = copy(next.title_buf[:], _cut_utf8(label, len(next.title_buf)))

	rect := _pane_rect(app)
	sess := app_attach_registered_session(app, id, _peer(&next), rect)
	if sess == nil do return false
	next.pane_id = mux_feat.multiplexer_add_terminal_pane(&app.mux, sess)
	pane := mux_feat.multiplexer_get_pane(&app.mux, next.pane_id)
	pane.is_floating = true
	pane.rect = rect

	next.prev_focused_pane_id = app.mux.focused_pane_id
	next.opened_from_overview = overview_is_open(&app.overview)
	app.peek = next
	app.gui.top_bar_popover = .None
	top_bar_bg_select_reset(&app.gui.top_bar_bg_sel)
	_leave_terminal(app)
	_focus(app, next.pane_id)
	app_sync_layout_and_winsize(app, false)
	damage.damage_mark_all(&sess.term.damage)
	_mark_dirty(app)
	return true
}

// app_peek_close lets the session go back to the background; its program keeps running.
app_peek_close :: proc(app: ^Term_App) {
	if app == nil || !app.peek.active do return
	peek := app.peek
	app.peek = {}

	_leave_terminal(app)
	had_focus := app.mux.focused_pane_id == peek.pane_id
	if p := mux_feat.multiplexer_get_pane(&app.mux, peek.pane_id); p != nil {
		sess_feat.session_provider_release(&app.mux.provider, p.session, false)
		p.session = nil
		terminal_view_release_pane(&app.term_view, peek.pane_id)
		mux_feat.multiplexer_close_pane(&app.mux, peek.pane_id, false)
	}
	// What took the focus meanwhile keeps it.
	if had_focus do _restore_focus(app, peek.prev_focused_pane_id)

	// Its card shows what became of it.
	if peer := _peer(&peek); peer == "" {
		_ = client_feat.client_list(&app.clients.local)
	} else if p := client_feat.client_set_peer(&app.clients, peer); p != nil && !p.lost {
		_ = client_feat.client_list(&p.c)
	}
	app.overview.stale = true
	_mark_dirty(app)
}

// app_peek_promote makes a tab of the peek's pane, without letting go of its session, and
// shows it.
app_peek_promote :: proc(app: ^Term_App) -> bool {
	if app == nil || !app.peek.active do return false
	peek := app.peek
	pane := mux_feat.multiplexer_get_pane(&app.mux, peek.pane_id)
	if pane == nil || pane.session == nil {
		app_peek_close(app)
		return false
	}
	app.peek = {}
	_leave_terminal(app)
	pane.is_floating = false
	_, tab_idx := tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, _title(&peek), peek.pane_id)
	_ = sess_feat.session_registry_remove(&app.session_reg, peek.session_id, _peer(&peek))
	overview_close(&app.overview)
	app_select_tab(app, tab_idx) // syncs layout and winsize, and marks its panes damaged
	_mark_dirty(app)
	return true
}

// _leave_terminal drops what the pointer and a key sequence were in the middle of, as the pane
// they were about is not the one in front any more.
@(private = "file")
_leave_terminal :: proc(app: ^Term_App) {
	keymap.resolver_reset(&app.key_resolver)
	mouse_clear_selection(&app.mouse)
	scrollbar_end_drag(app)
	app.mouse.is_down = false
	app.mouse.hover_link = {}
	app.mouse.hovered_scrollbar = 0
}

@(private = "file")
_focus :: proc(app: ^Term_App, pane_id: u32) {
	if old := mux_feat.multiplexer_get_focused_pane(&app.mux); old != nil && old.session != nil && old.id != pane_id {
		mouse_protocol_report_focus(old.session, false, old.surface_id)
	}
	if !mux_feat.multiplexer_focus_pane(&app.mux, pane_id) do return
	if p := mux_feat.multiplexer_get_pane(&app.mux, pane_id); p.session != nil {
		mouse_protocol_report_focus(p.session, true, p.surface_id)
	}
}

// _restore_focus: the pane that had it, or the shown tab's when that one is gone.
@(private = "file")
_restore_focus :: proc(app: ^Term_App, pane_id: u32) {
	pane_id := pane_id
	if mux_feat.multiplexer_get_pane(&app.mux, pane_id) == nil {
		_, tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
		if tab == nil do return
		pane_id = tab.active_pane_id
	}
	_focus(app, pane_id)
}

@(private = "file")
_mark_dirty :: proc(app: ^Term_App) {
	pipeline.composer_pipeline_mark_dirty(&app.composer.pipe, POPUP_LAYER_ID)
	scheduler.scheduler_mark_damage(&app.composer.sched, POPUP_LAYER_ID)
	app_mark_chrome_dirty(app)
}

// ----------------------------------------------------------------------------
// While it is open
// ----------------------------------------------------------------------------

// app_peek_sync ends a peek that is not in front any more. Runs before every gui frame.
app_peek_sync :: proc(app: ^Term_App) {
	if !app.peek.active do return
	if (app.peek.opened_from_overview && !overview_is_open(&app.overview)) || app.mux.focused_pane_id != app.peek.pane_id {
		app_peek_close(app)
	}
}

// app_peek_sync_rect places the terminal after the other panes were laid out.
app_peek_sync_rect :: proc(app: ^Term_App) {
	if !app.peek.active do return
	if p := mux_feat.multiplexer_get_pane(&app.mux, app.peek.pane_id); p != nil do p.rect = _pane_rect(app)
}

peek_has_work :: proc(p: ^Peek_State) -> bool {
	return p != nil && p.active && (p.pending_close || p.pending_promote)
}

// app_peek_run carries out what was clicked in the last frame.
app_peek_run :: proc(app: ^Term_App) -> (ran: bool) {
	if !peek_has_work(&app.peek) do return false
	if app.peek.pending_promote do _ = app_peek_promote(app)
	else do app_peek_close(app)
	return true
}

// app_peek_action decides about a shortcut pressed in a peek: handled = false lets it run, on
// the peeked terminal. One of the Overview's ends the peek first; the others would act on
// panes and tabs that cannot be seen, so they do nothing.
app_peek_action :: proc(app: ^Term_App, action: Action_Id) -> (handled: bool) {
	if !app.peek.active || action in PEEK_ACTIONS do return false
	if action not_in OVERVIEW_SHORTCUTS do return true
	app_peek_close(app)
	return app_overview_shortcut(app, action)
}

// app_pane_at is the pane under a physical position: in a peek only its own, as the panes
// below are covered.
app_pane_at :: proc(app: ^Term_App, mx, my: f32) -> ^mux_feat.Pane_Entry {
	if !app.peek.active do return mux_feat.multiplexer_pane_at(&app.mux, mx, my)
	p := mux_feat.multiplexer_get_pane(&app.mux, app.peek.pane_id)
	if p == nil do return nil
	inside := mx >= p.rect[0] && mx <= p.rect[0] + p.rect[2] && my >= p.rect[1] && my <= p.rect[1] + p.rect[3]
	return p if inside else nil
}

// app_pane_covered: a peek is in front of pane, which is not its own.
app_pane_covered :: proc(app: ^Term_App, pane: ^mux_feat.Pane_Entry) -> bool {
	return app.peek.active && pane.id != app.peek.pane_id
}

// peek_scrollbar_geometry puts the scrollbar in the padding right of the terminal: the gui draws
// it, and the terminal covers the gui.
peek_scrollbar_geometry :: proc(pane: ^mux_feat.Pane_Entry, scale: f32) -> Scrollbar_Geometry {
	geo := scrollbar_geometry_for_pane(pane, scale)
	if geo.valid do geo.track_x = pane.rect[0] + pane.rect[2] + (PEEK_PAD - SCROLLBAR_WIDTH) / 2 * max(f32(1), scale)
	return geo
}

// ----------------------------------------------------------------------------
// The sheet
// ----------------------------------------------------------------------------

// Catppuccin Mocha
@(private = "file")
SCRIM :: gui.Color(0x11111B99) // crust, 60%
@(private = "file")
SHEET_BG :: gui.Color(0x1E1E2EFF) // base
@(private = "file")
SHEET_BORDER :: gui.Color(0x45475AFF) // surface1
@(private = "file")
SHEET_TOP_HIGHLIGHT :: gui.Color(0xFFFFFF1A)
@(private = "file")
SHEET_SHADOW :: gui.Shadow{offset = {0, 10}, blur = 28, color = 0x0000008C}
@(private = "file")
SHEET_RADIUS :: f32(12)
@(private = "file")
HEADER_BG :: gui.Color(0x181825FF) // mantle
@(private = "file")
TEXT :: gui.Color(0xCDD6F4FF)
@(private = "file")
TEXT_SOFT :: gui.Color(0xA6ADC8FF) // subtext0
@(private = "file")
CHIP_BG :: gui.Color(0x313244FF) // surface0
@(private = "file")
BADGE_H :: f32(18)
@(private = "file")
BUTTON_H :: f32(26)

@(private = "file")
Button_Look :: struct {
	bg, hover, text, keycap_bg, keycap_text: gui.Color,
}
@(private = "file")
BUTTON_PLAIN :: Button_Look{0x45475AFF, 0x585B70FF, TEXT, CHIP_BG, TEXT_SOFT}
@(private = "file")
BUTTON_PRIMARY :: Button_Look{0x89B4FAFF, 0xB4BEFEFF, 0x11111BFF, 0x11111B33, 0x11111BFF}

@(private = "file")
Scrim_Press :: struct {
	repeated: bool, // the last press was the second or later of a multiple click
}

// gui_peek_build draws everything of a peek but its terminal, and keeps what was clicked.
gui_peek_build :: proc(ui: ^gui.Ui, peek: ^Peek_State, layout: ^Layout_State, mux: ^mux_feat.Multiplexer, mouse: ^Mouse_State, density: f32) {
	if peek == nil || !peek.active do return
	p := term_palette()
	sheet := peek_geometry(layout, density).sheet

	scrim_style := gui.Style {
		position = .Absolute,
		inset    = {left = gui.px(0), top = gui.px(0)},
		width    = gui.px(ui.width),
		height   = gui.px(ui.height),
	}
	scrim := gui.node_open(ui, "peek_scrim", scrim_style, {bg = term_color(p.scrim), flags = {.Hit, .Modal}})
	defer gui.node_close(ui)
	// The second click of a double click on the card that opened the peek does not close it.
	// The gui knows the count only in the frame of the press.
	press := gui.state(ui, scrim, Scrim_Press)
	if clicks := gui.mouse_clicks(ui); press != nil && clicks > 0 do press.repeated = clicks > 1
	if .Clicked in gui.response(ui, scrim) && (press == nil || !press.repeated) do peek.pending_close = true

	// A press on the sheet's own edge is not one on the scrim. Presses on the terminal do not
	// come here at all (gui_host_peek_in_front).
	sheet_style := gui.Style {
		position  = .Absolute,
		inset     = {left = gui.px(sheet.x), top = gui.px(sheet.y)},
		width     = gui.px(sheet.w),
		height    = gui.px(sheet.h),
		padding   = {left = gui.px(1), right = gui.px(1), top = gui.px(1), bottom = gui.px(1)},
		direction = .Column,
	}
	gui.node_open(ui, "peek_sheet", sheet_style, {
		bg            = term_color(p.canvas_bg),
		border_color  = term_color(p.border_strong if p.scheme == .Light else p.surface_raised),
		border_width  = 1,
		top_highlight = term_color(p.top_highlight_strong),
		radius        = SHEET_RADIUS,
		shadow        = term_shadow(p.shadow_card_selected),
		flags         = {.Hit, .Clip},
	})
	_header(ui, peek)
	gui.node_close(ui)

	pane := mux_feat.multiplexer_get_pane(mux, peek.pane_id)
	if pane == nil || layout == nil do return
	if geo := peek_scrollbar_geometry(pane, layout.metrics.scale); geo.valid {
		hovered := mouse != nil && mouse.hovered_scrollbar == pane.id
		dragged := mouse != nil && mouse.scrollbar_pane_id == pane.id
		pane_scrollbar_thumb(ui, geo, 1 / max(f32(1), density), hovered, dragged, u64(pane.id))
	}
}

@(private = "file")
_header :: proc(ui: ^gui.Ui, peek: ^Peek_State) {
	p := term_palette()
	header_style := gui.Style {
		height      = gui.px(PEEK_HEADER_H),
		padding     = {left = gui.px(14), right = gui.px(6)},
		align_items = .Center,
		column_gap  = gui.px(8),
		shrink      = 0,
	}
	gui.node_open(ui, "peek_header", header_style, {bg = term_color(p.mantle_bg), flags = {.Hit}})
	defer gui.node_close(ui)

	gui.node_open(ui, "peek_name", {grow = 1, min_width = gui.px(0), align_items = .Center, column_gap = gui.px(8)}, {})
	gui.node_open(ui, "peek_title_clip", {min_width = gui.px(0), overflow = {.Clip, .Clip}}, {flags = {.Clip}})
	gui.node_open(ui, "peek_title", {shrink = 0}, {text_color = term_color(p.text), font_size = 13, font_weight = .Semi_Bold}, _title(peek))
	gui.node_close(ui)
	gui.node_close(ui)
	_chip(ui, "Background", term_color(p.surface), term_color(p.text_muted))
	gui.node_close(ui)

	btn_primary := Button_Look{
		bg          = term_color(p.accent),
		hover       = term_color(p.accent_hover),
		text        = term_color(p.text_on_accent),
		keycap_bg   = term_color(p.keycap_on_accent_bg),
		keycap_text = term_color(p.text_on_accent),
	}
	btn_plain := Button_Look{
		bg          = term_color(p.surface if p.scheme == .Light else p.surface_raised),
		hover       = term_color(p.surface_hover),
		text        = term_color(p.text),
		keycap_bg   = term_color(p.surface_raised if p.scheme == .Light else p.surface),
		keycap_text = term_color(p.text_muted),
	}
	if _button(ui, "Open in Tab", "", btn_primary, 1) do peek.pending_promote = true
	buf: [32]u8
	close_key := keymap.sequence_format({chords = {0 = PEEK_CLOSE_CHORD}, len = 1}, TERM_HOST_PLATFORM, buf[:])
	if _button(ui, "Done", close_key, btn_plain, 2) do peek.pending_close = true
}

@(private = "file")
_chip :: proc(ui: ^gui.Ui, text: string, bg, color: gui.Color) {
	style := gui.Style {
		height      = gui.px(BADGE_H),
		padding     = {left = gui.px(7), right = gui.px(7)},
		align_items = .Center,
		shrink      = 0,
	}
	gui.node_open(ui, "peek_chip", style, {bg = bg, radius = BADGE_H / 2})
	gui.node_open(ui, "peek_chip_text", {shrink = 0}, {text_color = color, font_size = 10}, text)
	gui.node_close(ui)
	gui.node_close(ui)
}

// _button cannot take the focus: the keys are the terminal's.
@(private = "file")
_button :: proc(ui: ^gui.Ui, label, keycap: string, look: Button_Look, key: u64) -> (clicked: bool) {
	style := gui.Style {
		height      = gui.px(BUTTON_H),
		padding     = {left = gui.px(12), right = gui.px(12 if keycap == "" else 4)},
		align_items = .Center,
		column_gap  = gui.px(7),
		shrink      = 0,
	}
	n := gui.node_open(ui, "peek_button", style, {}, key = key)
	defer gui.node_close(ui)
	r := gui.response(ui, n)
	gui.node_set_visual(ui, n, {
		bg     = look.hover if r & {.Hovered, .Pressed} != {} else look.bg,
		radius = BUTTON_H / 2,
		cursor = .Pointer,
		flags  = {.Hit},
	})
	gui.node_open(ui, "peek_button_label", {shrink = 0}, {text_color = look.text, font_size = 12, font_weight = .Semi_Bold}, label)
	gui.node_close(ui)
	if keycap != "" do _chip(ui, keycap, look.keycap_bg, look.keycap_text)
	return .Clicked in r
}
