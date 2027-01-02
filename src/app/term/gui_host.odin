package term

// Gui_Host_State: Term's one gui.Ui, with what it needs from the outside: fonts, clipboard,
// SDL input, the renderer, and the water pass behind a Custom command.
//
// gui works in window coordinates (logical pixels); the GPU side works in physical ones.
// Every proc here does nothing on a host that was not initialized.

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:time"
import "core:unicode/utf8"
import "vendor:sdl3"
import contract "../../../packages/composer/backend"
import "../../../packages/composer/cmd"
import "../../../packages/composer/cmd/prim"
import "../../../packages/composer/cmd/sprite"
import "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import km_pkg "../../../packages/keymap"
import tc "../../../packages/text/core"
import cursor "../../../packages/vt/cursor"
import tabs_feat "../../features/tabs"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import client_feat "../../features/session_client"
import snapshot "../../core/render/snapshot"
import core_theme "../../core/theme"
import plat_clip "../../platform/clipboard"
import plat_font "../../platform/font"

// gui.Visual.custom of the water of a file drop.
GUI_CUSTOM_WATER :: u64(1)

// Design value: logical pixels per wheel step.
GUI_WHEEL_STEP :: f32(40)

@(private = "file")
SCANCODE_COUNT :: 512 // SDL_SCANCODE_COUNT, SDL_scancode.h

@(private = "file")
FONT_PATH_BYTES :: 4096

@(private = "file")
POINTER_AWAY :: f32(-1) // left of and above every node

@(private = "file")
Mouse_Buttons :: bit_set[0 ..< 32;u32]

// Gui_Host_State must not move after init: ui points to keymap and to itself.
Gui_Host_State :: struct {
	ui:             gui.Ui,
	keymap:         km_pkg.Keymap,
	renderer:       ^cmd.Gui_Renderer, // on the heap: its sprites point to its shaper
	water:          Water_Pass,
	water_shown:    bool,
	device:         contract.Gpu_Device,
	queue:          contract.Gpu_Queue,
	format:         contract.Gpu_Format,
	size:           [2]f32, // logical pixels
	density:        f32, // physical pixels per logical one
	allocator:      runtime.Allocator,
	ready:          bool,

	pointer_inside: bool, // the pointer is over the gui, or was pressed there and is still held
	buttons:        Mouse_Buttons, // pressed over the gui: their release belongs to it too
	left_sent:      bool, // the gui saw the left button go down
	blurring:       bool, // pressed outside: the next frame takes the focus away
	keys:           [SCANCODE_COUNT]bool, // pressed in the gui: their release belongs to it too

	text_active:    bool, // a text widget has focus
	text_rect:      gui.Layout_Rect,
	term_text_rect: gui.Layout_Rect, // last SDL_SetTextInputArea sent for terminal cursor
	actions:        [gui.KEY_QUEUE]Action_Id, // shortcuts the gui passed on, not yet run
	action_count:   int,
	draw_error:     prim.Push_Error, // of the last encode, to report each failure once

	// Set by the owner after init; nil = there is none.
	overview:       ^Overview_State,
	peek:           ^Peek_State,
	layout:         ^Layout_State,
	tabs:           ^tabs_feat.Tabs_Manager,
	quit:           ^App_Quit_State,
	takeover:       ^Takeover_Dialog_State,
	settings:       ^Settings_State,
	search:            ^Search_State,
	cmd_center:        ^Command_Center_State,
	mux:               ^mux_feat.Multiplexer,
	clients:           ^client_feat.Client_Set,
	session_reg:       ^sess_feat.Session_Registry,
	automation_notice: ^Automation_Notice,
	term_km:           ^km_pkg.Keymap,
	mouse:             ^Mouse_State,
	ime:               ^Ime_State,
	divider_anim:      ^Divider_Anim_State,
	drop_effect:       ^Drop_Effect_State,
	window_focused:    ^bool, // nil = it always is
	config:            ^App_Config, // for the corner of the status pill
	snapshots:         ^snapshot.Snapshot_Store, // the pictures its cards name
	icons:             Program_Icon_Store, // OSC 8403 + KGP copied 64x64 premul program icons
	overview_shown: bool, // in the last frame
	images_gone:    int, // pictures of the last encode that were replaced or dropped since the frame
	last_scheme:    core_theme.Color_Scheme, // invalidates chrome on Dark/Light switch

	// Dialogs: hash of inputs to invalidate on animation/state change, and pending results.
	dialog_sig:       u64,
	quit_res:         gui_widgets.Dialog_Result,
	quit_has_res:     bool,
	takeover_res:     gui_widgets.Dialog_Result,
	takeover_has_res: bool,
	settings_res:     gui_widgets.Settings_Result,
	settings_has_res: bool,

	// Search bar: hash of inputs + pending result + last rendered capsule rect.
	search_sig:       u64,
	search_res:       Search_Bar_Result,
	search_has_res:   bool,
	search_rect:      gui.Layout_Rect,

	// Pane overlays (floating surface frames + banners + scrollbars + dividers + cursors + drop).
	pane_chrome_sig:    u64,
	popup_opacity_anim: Popup_Opacity_Anim,
	popup_opacity:      f32,

	// What was done to a popup's frame, drained by the owner. Pane ids, 0 = none.
	popup_minimize:   u32,
	popup_maximize:   u32,
	popup_close:      u32,
	popup_drag:       Popup_Drag,
	popup_held:       u32, // whose pill the button is down on
	popup_resize:     Popup_Drag,
	popup_sizing:     u32, // whose resize handle the button is down on

	// Command Center palette: hash of inputs + pending result.
	cc_sig:           u64,
	cc_res:           gui_widgets.Palette_Result,
	cc_has_res:       bool,

	// Identity pill (overview/covered fallback) & active top bar navigation state.
	pill:                   Gui_Pill_Geometry,
	pill_sig:               u64, // hash of the pill's inputs; a change invalidates the gui
	pill_hover:             Gui_Pill_Part,
	pill_action:            Action_Id, // badge/title click, drained by the owner
	pill_menu:              bool,      // right click on the pill, drained by the owner
	pill_menu_pos:          [2]f32,    // logical coords of right click on the pill
	top_bar_sig:            u64,
	top_bar_popover:        Top_Bar_Popover_Kind,
	popup_cuts:             Popup_Cuts, // the panels in front of the popups
	top_bar_scroll:         Top_Bar_Scroll_State,
	top_bar_bg_sel:         Top_Bar_Bg_Select_State,
	top_bar_res:            Top_Bar_Result,
	top_bar_popup_right_x:  f32,
	visible_tab_ids:        [TOP_BAR_MAX_VISIBLE_TABS]u32,
	visible_tab_count:      int,

	// Attention toast: hash of its inputs, spring anim state, and its clicks, drained by the owner.
	toast_sig:          u64,
	toast_anim:         Attention_Toast_Anim,
	toast_open_tab:     u32, // id of the tab to show, 0 = none
	toast_open_waiting: bool,
	toast_right:        f32, // its right edge once it rests, 0 = no toast
	notice:             Tab_Notice, // from the tab on screen; in the toast's place when no tab waits

	// Popup chips: hash of their inputs, and their clicks, drained by the owner.
	popup_chips_sig:   u64,
	popup_open:        Overview_Target, // the popup to focus, kind None = none
	popup_open_all:    bool,
	popup_new_clicked: bool, // top-bar New Popup button, drained by the owner

	zoom_res:          Zoom_Pill_Result, // clicks on the Zoom Pill, drained by the owner
	status_drop:       Status_Drop, // drained by the owner
	banner_takeover:   bool, // clicked automation take-over banner, drained by the owner
	pane_hover_action: Pane_Hover_Action, // hover button click in a pane's status corner, drained by the owner
	pane_notice:       Pane_Notice, // recent notification in a tiled pane's status corner
	pane_hover_anim:   Pane_Hover_Anim, // critically-damped entrance/exit spring for hover actions
	status_drag_pane:  u32, // tiled pane whose status pill is actively dragged; 0 = none
	pointer_pos:       [2]f32, // last known logical pointer pos in window (POINTER_AWAY when outside)
}

// Popup_Drag is how far the user dragged a popup by its action pill, or its resize handle, since
// the owner last looked.
Popup_Drag :: struct {
	pane_id: u32, // 0 = none
	started: bool, // the press is part of it
	delta:   [2]f32, // logical pixels
}

// gui_host_init overwrites h: destroy a live host first. After a failure h holds nothing.
gui_host_init :: proc(
	h: ^Gui_Host_State,
	device: contract.Gpu_Device,
	queue: contract.Gpu_Queue,
	format: contract.Gpu_Format,
	size: [2]f32,
	density: f32,
	allocator := context.allocator,
) -> bool {
	if h == nil do return false
	h^ = {
		device    = device,
		queue     = queue,
		format    = format,
		size      = size,
		density   = density,
		allocator = allocator,
	}
	if reason := _gui_host_create(h); reason != "" {
		fmt.eprintfln("term: gui: %s", reason)
		gui_host_destroy(h)
		return false
	}
	h.ready = true
	return true
}

@(private = "file")
_gui_host_create :: proc(h: ^Gui_Host_State) -> (failure: string) {
	allocator := h.allocator
	path_buf: [FONT_PATH_BYTES]u8
	font, found := _gui_font(path_buf[:])
	if !found do return "no UI font found"

	h.renderer = new(cmd.Gui_Renderer, allocator)
	if h.renderer == nil do return "out of memory"
	fonts := sprite.Font_Set{system_fallback = true}
	fonts.weights[.Regular] = font
	symbols: [1]sprite.Font_Source
	if path, ok := plat_font.resolve_font_path(plat_font.SYMBOLS_FONT_PATH); ok {
		symbols[0].path = path
		fonts.fallbacks = symbols[:]
	}
	if err := cmd.gui_renderer_init(h.renderer, h.device, h.queue, h.format, {fonts = fonts}, allocator); err != nil {
		return fmt.tprintf("renderer: %v", err)
	}
	if err := cmd.gui_renderer_set_target(h.renderer, h.size * h.density, h.density); err != .None {
		return fmt.tprintf("window of %v at density %v: %v", h.size, h.density, err)
	}
	if !_gui_water_init(h) do return "water pass"
	_ = program_icon_store_init(&h.icons, h.device, h.queue)

	problems, keys_ok := term_gui_keymap_init(&h.keymap, km_pkg.platform_host(), allocator)
	// The pane's keymap has the same shortcuts and has already reported their warnings.
	for p in problems do if p.severity == .Error do fmt.eprintfln("term: gui keymap: %s", p.message)
	if !keys_ok do return "keymap"

	cfg := gui.DEFAULT_CONFIG
	cfg.keymap = &h.keymap
	cfg.measure_text = cmd.gui_renderer_measure_proc
	cfg.measure_user = h.renderer
	cfg.text_carets = cmd.gui_renderer_carets_proc
	cfg.text_carets_user = h.renderer
	cfg.clipboard_get = _gui_clipboard_get
	cfg.clipboard_set = _gui_clipboard_set
	if err := gui.init(&h.ui, cfg, allocator); err != nil do return fmt.tprintf("init: %v", err)
	h.pointer_pos = {POINTER_AWAY, POINTER_AWAY}
	gui.input_mouse_move(&h.ui, POINTER_AWAY, POINTER_AWAY) // until the first motion
	return ""
}

// gui_host_destroy also takes a host that was never, or only partly, made.
gui_host_destroy :: proc(h: ^Gui_Host_State) {
	if h == nil do return
	gui.destroy(&h.ui)
	km_pkg.keymap_destroy(&h.keymap)
	water_pass_destroy(&h.water)
	program_icon_store_destroy(&h.icons)
	if h.renderer != nil {
		cmd.gui_renderer_destroy(h.renderer)
		free(h.renderer, h.allocator)
	}
	h^ = {}
}

// gui_host_resize takes the window's new size and density.
gui_host_resize :: proc(h: ^Gui_Host_State, size: [2]f32, density: f32) {
	if !h.ready || (size == h.size && density == h.density) do return
	if err := cmd.gui_renderer_set_target(h.renderer, size * density, density); err != .None {
		fmt.eprintfln("term: gui: window of %v at density %v: %v", size, density, err)
		return
	}
	h.size = size
	if density != h.density {
		h.density = density
		water_pass_destroy(&h.water)
		if !_gui_water_init(h) do fmt.eprintln("term: gui: water pass")
	}
	gui.invalidate(&h.ui)
}

// ----------------------------------------------------------------------------
// Frame
// ----------------------------------------------------------------------------

gui_host_top_bar_has_pending :: proc(h: ^Gui_Host_State) -> bool {
	r := &h.top_bar_res
	return r.select_group_id != 0 || r.select_ungrouped || r.active_group_clicked ||
		r.new_group_clicked || r.select_tab_id != 0 || r.close_tab_id != 0 || r.new_tab_clicked ||
		r.tab_overflow_clicked || r.tab_menu_tab_id != 0 || r.group_menu_id != 0 || r.overview_clicked ||
		r.move_tab_id != 0 || r.move_group_id != 0 ||
		r.popup_toggle.kind != .None || r.popup_close.kind != .None || r.popup_new_clicked || r.popups_open_overview ||
		r.bg_open_overview || r.bg_peek_id != 0 || r.bg_attach_id != 0 || r.bg_kill_count > 0
}

// gui_host_wait_ms is how long the gui can sleep: 0 when it has work at now, -1 when only
// input can wake it. now is the clock of gui_host_frame.
gui_host_wait_ms :: proc(h: ^Gui_Host_State, now: time.Duration) -> i32 {
	if !h.ready do return -1
	if h.action_count > 0 || h.pill_action != .None || h.pill_menu || gui_host_top_bar_has_pending(h) || h.toast_open_tab != 0 || h.toast_open_waiting || h.popup_open.kind != .None || h.popup_open_all || h.popup_new_clicked || h.popup_minimize != 0 || h.popup_maximize != 0 || h.popup_close != 0 || h.popup_drag.pane_id != 0 || h.popup_resize.pane_id != 0 || h.zoom_res != {} || h.status_drop.pane_id != 0 || h.banner_takeover || h.pane_hover_action.pane_id != 0 || h.quit_has_res || h.takeover_has_res || h.settings_has_res || h.search_has_res || h.cc_has_res || overview_has_work(h.overview) || peek_has_work(h.peek) || gui.wants_frame(&h.ui, now) do return 0
	deadline, ok := gui.next_wake(&h.ui)
	if !ok do return -1
	ms := (deadline - now + time.Millisecond - 1) / time.Millisecond
	return i32(clamp(i64(ms), 1, i64(max(i32))))
}

// gui_host_sync checks app-side state hashes (pill, toast, popup chips, dialogs, search, pane chrome,
// command center) and invalidates the gui immediately when anything changed. Call before
// app_gui_wait_ms / needs_frame so background state changes never wait for user input.
gui_host_sync :: proc(h: ^Gui_Host_State, water: bool) {
	if h == nil || !h.ready do return
	if water != h.water_shown {
		h.water_shown = water
		gui.invalidate(&h.ui)
	}
	if shown := overview_is_shown(h.overview); shown != h.overview_shown {
		h.overview_shown = shown
		gui.invalidate(&h.ui)
	}
	if cur_scheme := core_theme.active_scheme; cur_scheme != h.last_scheme {
		h.last_scheme = cur_scheme
		gui.invalidate(&h.ui)
	}
	if h.config != nil && program_icon_sync_user_config(&h.icons, &h.config.program_icons_cfg) {
		gui.invalidate(&h.ui)
	}
	if program_icon_sync_mux(&h.icons, h.mux) do gui.invalidate(&h.ui)
	if _gui_host_hard_covered(h) && h.top_bar_popover != .None {
		h.top_bar_popover = .None
		top_bar_bg_select_reset(&h.top_bar_bg_sel)
		gui.invalidate(&h.ui)
	}
	_gui_host_pill_sync(h)
	_gui_host_top_bar_sync(h)
	_gui_host_toast_sync(h)
	_gui_host_popup_chips_sync(h)
	_gui_host_dialog_sync(h)
	_gui_host_search_sync(h)
	_gui_host_pane_chrome_sync(h)
	_gui_host_cc_sync(h)
}

// gui_host_frame builds a frame when one is due. True when the gui's layer must be drawn
// again; water moves in every frame it is shown.
gui_host_frame :: proc(h: ^Gui_Host_State, now: time.Duration, water: bool) -> (damaged: bool) {
	if !h.ready do return false
	gui_host_sync(h, water)
	if !gui.wants_frame(&h.ui, now) do return water

	gui.frame_begin(&h.ui, h.size.x, h.size.y, now)
	_gui_host_build(h)
	gui.frame_end(&h.ui)
	gui_host_frame_done(h)
	return h.ui.has_damage || water
}

@(private = "file")
_gui_host_window_focused :: proc(h: ^Gui_Host_State) -> bool {
	return h.window_focused == nil || h.window_focused^
}

// _gui_host_pill_sig hashes the pill's inputs so a tab, group, focus or reveal change asks for
// a frame even when no pointer event arrived. Zero allocations.
@(private = "file")
_gui_host_pill_sig :: proc(h: ^Gui_Host_State) -> u64 {
	props, ok := identity_pill_view_props(h.layout, h.tabs, h.density, h.pill_hover, _gui_host_window_focused(h), h.mux, h.clients)
	if !ok do return 0
	mix :: proc(p, v: u64) -> u64 { return (p ~ v) * 0x100000001B3 }
	p: u64 = 0xCBF29CE484222325
	for v in ([?]f32{props.screen_w, props.bar_h, props.offset_y, props.alpha, props.traffic_clearance, props.window_margin}) {
		p = mix(p, u64(transmute(u32)(v)))
	}
	p = mix(p, u64(props.group_color))
	p = mix(p, (u64(1 if props.dimmed else 0) << 2) | (u64(1 if props.interactive else 0) << 1) | u64(1 if props.is_fullscreen else 0))
	p = mix(p, u64(props.hovered))
	for c in props.title do p = mix(p, u64(c))
	for c in props.group_name do p = mix(p, u64(c))
	return p
}

@(private = "file")
_gui_host_pill_sync :: proc(h: ^Gui_Host_State) {
	sig := _gui_host_pill_sig(h)
	if sig != h.pill_sig {
		h.pill_sig = sig
		gui.invalidate(&h.ui)
	}
}

@(private = "file")
_gui_host_top_bar_sync :: proc(h: ^Gui_Host_State) {
	sig := top_bar_sync_sig(h.tabs, h.mux, h.clients, &h.icons, h.session_reg, h.top_bar_popover, &h.top_bar_bg_sel)
	if sig != h.top_bar_sig {
		h.top_bar_sig = sig
		gui.invalidate(&h.ui)
	}
}

@(private = "file")
_gui_host_hard_covered :: proc(h: ^Gui_Host_State) -> bool {
	return _gui_host_dialog_active(h) || (h.peek != nil && h.peek.active)
}

@(private = "file")
_gui_host_top_bar_covered :: proc(h: ^Gui_Host_State) -> bool {
	return h.overview_shown || _gui_host_hard_covered(h)
}

// _gui_host_attention is the tab the toast is about, unless something covers the top bar.
@(private = "file")
_gui_host_attention :: proc(h: ^Gui_Host_State) -> (top: Attention_Tab, ok: bool) {
	if _gui_host_top_bar_covered(h) do return {}, false
	return attention_tab(h.tabs, h.mux, h.visible_tab_ids[:h.visible_tab_count])
}

// _gui_host_notice is the notification of the tab on screen, nil once it ended or its tab left.
@(private = "file")
_gui_host_notice :: proc(h: ^Gui_Host_State) -> ^Tab_Notice {
	if h.notice.tab_id == 0 || h.tabs == nil || _gui_host_top_bar_covered(h) do return nil
	_, tab := tabs_feat.tabs_manager_get_active(h.tabs)
	return &h.notice if tab != nil && tab.id == h.notice.tab_id else nil
}

// _gui_host_toast_sync leaves out where the toast is: that follows the pill, which has its own hash.
@(private = "file")
_gui_host_toast_sync :: proc(h: ^Gui_Host_State) {
	mix :: proc(p, v: u64) -> u64 { return (p ~ v) * 0x100000001B3 }
	p: u64 = 0xCBF29CE484222325
	if top, ok := _gui_host_attention(h); ok {
		context_buf: [ATTENTION_CONTEXT_BYTES]u8
		props := attention_toast_props(h.tabs, top, {}, 1, &context_buf, h.mux, h.clients)
		p = mix(p, u64(top.tab_id))
		p = mix(p, u64(top.status))
		p = mix(p, u64(top.more))
		p = mix(p, program_avatar_hash(_gui_host_tab_avatar(h, top.tab_id)))
		p = mix(p, u64(len(props.title))) // keeps title and context apart
		for b in transmute([]u8)props.title do p = mix(p, u64(b))
		for b in transmute([]u8)props.context_label do p = mix(p, u64(b))
	} else if notice := _gui_host_notice(h); notice != nil {
		p = mix(p, u64(notice.seq) | (u64(1) << 32))
		p = mix(p, program_avatar_hash(_gui_host_tab_avatar(h, notice.tab_id)))
	}
	if p != h.toast_sig {
		h.toast_sig = p
		gui.invalidate(&h.ui)
	}
}

TOP_BAR_GAP :: f32(8) // logical pixels: between pill, toast and chips, and to the window's edge
TOP_BAR_TITLE_MIN :: f32(40) // a longer tab title keeps this much
TOP_BAR_TOAST_ROOM :: f32(104) // what the toast gets before the popup stack keeps all its avatars

// Top_Bar_Fit is how the top bar gives way in a narrow window (9p).
Top_Bar_Fit :: struct {
	compact:     bool, // the toast drops what it can spare
	max_title_w: f32, // 0 = the tab title has the room it wants
	toast_max_w: f32,
}

// top_bar_fit shares the width in a fixed order. The chips count as stacked from the start, so
// they give way first (they spread out again in what is left over); then the toast goes from
// toast_w to toast_compact_w; the tab title is cut last. pill is the pill with its whole title,
// title_w wide. toast_w and chips_w are 0 without a toast or chips.
top_bar_fit :: proc "contextless" (window_w: f32, pill: gui.Layout_Rect, title_w, toast_w, toast_compact_w, chips_w: f32) -> (fit: Top_Bar_Fit) {
	room := window_w - TOP_BAR_GAP - pill.x // for pill and toast
	if chips_w > 0 do room -= chips_w + TOP_BAR_GAP
	needs := pill.w
	if toast_w > 0 {
		room -= TOP_BAR_GAP
		fit.compact = pill.w + toast_w > room
		needs += toast_compact_w if fit.compact else toast_w
	}
	pill_w := pill.w
	if needs > room {
		fit.max_title_w = max(title_w - (needs - room), TOP_BAR_TITLE_MIN)
		pill_w -= max(title_w - fit.max_title_w, 0)
	}
	// Past the title's minimum the stack gives up avatars before the toast is cut off.
	fit.toast_max_w = max(room - pill_w, toast_compact_w)
	return
}

// _gui_host_tab_avatar is the picture of the program that a toast about the tab is from.
@(private = "file")
_gui_host_tab_avatar :: proc(h: ^Gui_Host_State, tab_id: u32) -> Program_Avatar {
	if h.tabs == nil || h.mux == nil || tab_id == 0 do return {}
	idx := tabs_feat.tabs_manager_tab_index(h.tabs, tab_id)
	if idx < 0 do return {}
	tab := &h.tabs.entries[idx]
	if np := app_tab_notified_pane(tab, h.mux); np != nil && np.session != nil {
		return program_avatar(&h.icons, np.session)
	}
	facts := app_tab_facts(tab, h.mux)
	if p := mux_feat.multiplexer_get_pane(h.mux, facts.first_pane_id); p != nil && p.session != nil {
		return program_avatar(&h.icons, p.session)
	}
	return {}
}

// _gui_host_toast_step is the toast to draw beside pill in this frame.
@(private = "file")
_gui_host_toast_step :: proc(h: ^Gui_Host_State, pill: gui.Layout_Rect, pill_alpha: f32) -> (props: gui_widgets.Toast_Props, shown: bool) {
	now := gui.frame_time(&h.ui)
	top, has_toast := _gui_host_attention(h)
	notice: ^Tab_Notice
	if !has_toast do notice = _gui_host_notice(h)
	if notice != nil {
		if now < notice.until {
			gui.request_wake(&h.ui, notice.until)
		} else {
			notice.tab_id = 0
			notice = nil
		}
	}
	avatar: Program_Avatar
	if has_toast do avatar = _gui_host_tab_avatar(h, top.tab_id)
	else if notice != nil do avatar = _gui_host_tab_avatar(h, notice.tab_id)
	props, _, shown = attention_toast_anim_step(&h.toast_anim, &h.ui, now, h.tabs, top, has_toast, pill, pill_alpha, notice, avatar, h.mux, h.clients)
	return
}

@(private = "file")
_gui_host_build_toast :: proc(h: ^Gui_Host_State, props: gui_widgets.Toast_Props) {
	// Keyed by tab or notification: a press on one toast is no click on the one that replaced it.
	tab_id, notice_seq := h.toast_anim.tab_id, h.toast_anim.notice_seq
	key := u64(tab_id) if notice_seq == 0 else u64(notice_seq) | (u64(1) << 32)
	res := gui_widgets.toast(&h.ui, props, key = key)
	if res.action_clicked {
		// A notification is from the tab on screen: there is nowhere to go, so a click ends it.
		if notice_seq == 0 do h.toast_open_tab = tab_id
		else {
			h.notice.tab_id = 0
			h.pane_notice.pane_id = 0
		}
	}
	if res.more_clicked do h.toast_open_waiting = true
	// Without the slide, clamped to max_width so a resize frame never leaks a stale width into popup_avail_w.
	toast_w := min(res.rect.w, props.max_width) if props.max_width > 0 else res.rect.w
	h.toast_right = props.x + toast_w
}

// _gui_host_build_top_bar draws the Group Switcher Pill, Active-Group Tab Strip Pill,
// Attention Toast, Unified Single Popup Pill, Ghost Flat Global Zone, and active popover.
@(private = "file")
_gui_host_build_top_bar :: proc(h: ^Gui_Host_State, pill: Gui_Pill_Props) {
	pill := pill
	h.toast_right = 0
	whole := gui_pill_geometry(&h.ui, pill)
	if !whole.visible {
		h.toast_anim.active = false
		h.toast_anim.t, h.toast_anim.vel = 0, 0
		h.toast_anim.has_time = false
		h.pill = {}
		return
	}

	margin := max(f32(8.0), pill.window_margin)
	pill_h := min(PILL_H, pill.bar_h)
	pill_y := (pill.bar_h - pill_h) * 0.5 + pill.offset_y

	chips: Popup_Chips_View = ---
	popup_chips_view(&chips, h.tabs, h.mux, &h.icons)

	// Far-right Ghost Flat Global Zone + Unified Single Popup Pill widths
	global_w := top_bar_global_zone_width(&h.ui, h.session_reg)
	popup_right_x := h.size.x - margin - global_w
	h.top_bar_popup_right_x = popup_right_x

	// Suppress Attention Toast while Overview, Peek, or a Dialog covers the terminal.
	toast: gui_widgets.Toast_Props
	toast_shown := false
	if _gui_host_top_bar_covered(h) {
		h.toast_anim.active = false
		h.toast_anim.t, h.toast_anim.vel = 0, 0
		h.toast_anim.has_time = false
	} else {
		toast, toast_shown = _gui_host_toast_step(h, whole.pill_rect, pill.alpha)
	}
	toast_w, toast_compact_w: f32
	compact_toast := toast
	compact_toast.context_label = ""
	compact_toast.hide_action = true
	if toast_shown {
		toast_w = gui_widgets.toast_measure_width(&h.ui, toast)
		toast_compact_w = gui_widgets.toast_measure_width(&h.ui, compact_toast)
	}

	// Only drop the "New Popup" label when 0 popups and the full label would crowd the bar.
	compact_empty := false
	if chips.count == 0 {
		full_np_w := top_bar_new_popup_width(&h.ui, false)
		min_left_need := margin + 240 + (toast_w + TOP_BAR_GAP if toast_shown else f32(0))
		compact_empty = min_left_need + TOP_BAR_GAP + full_np_w > popup_right_x
	}
	popup_w := popup_chips_unified_width(&h.ui, chips.count, compact_empty)
	right_wall := popup_right_x - popup_w - TOP_BAR_GAP

	toast_reserve := f32(0)
	if toast_shown {
		full_need := min(toast_w, f32(300)) + TOP_BAR_GAP
		if right_wall - full_need >= margin + 360 {
			toast_reserve = full_need
		} else {
			toast_reserve = toast_compact_w + TOP_BAR_GAP
		}
	}
	max_left_right_x := max(margin + 200, right_wall - toast_reserve)

	tb_res: Top_Bar_Result
	top_bar_build_navigation(
		&h.ui, pill, h.tabs, h.mux, h.clients, &h.icons, h.session_reg, &h.top_bar_scroll,
		max_left_right_x, h.pointer_pos,
		h.top_bar_popover == .Background, h.overview_shown,
		&tb_res,
	)

	// Record visible tabs so attention_tab knows what is shown in the active strip;
	// if visibility changed (e.g. horizontal scroll), re-run once so toast stays in sync.
	vis_changed := tb_res.visible_tab_count != h.visible_tab_count
	if !vis_changed {
		for i in 0 ..< tb_res.visible_tab_count {
			if tb_res.visible_tab_ids[i] != h.visible_tab_ids[i] {
				vis_changed = true
				break
			}
		}
	}
	h.visible_tab_ids = tb_res.visible_tab_ids
	h.visible_tab_count = tb_res.visible_tab_count
	if vis_changed do gui.request_wake(&h.ui, gui.frame_time(&h.ui))

	// Sync h.pill rect to the leftmost pill (traffic-light anchor).
	h.pill = whole
	h.pill.pill_rect = tb_res.left_pill_rect

	// Attention Toast beside the Tab Strip Pill (always strictly left of right_wall).
	if toast_shown {
		toast_x := tb_res.left_end_x + TOP_BAR_GAP
		// In a narrow window the popup stack gives up avatars before the toast is cut off.
		if missing := toast_x + TOP_BAR_TOAST_ROOM - right_wall; missing > 0 && chips.count > 1 {
			given := clamp(popup_w - popup_chips_unified_width(&h.ui, chips.count, compact_empty, max_avatars = 1), 0, missing)
			popup_w -= given
			right_wall += given
		}
		avail_toast_w := max(f32(0), right_wall - toast_x)
		if toast_w > avail_toast_w + 1 && avail_toast_w < 260 && h.toast_anim.notice_seq == 0 {
			toast = compact_toast
		}
		// The title needs the room more than the picture: back to the small dot.
		if avail_toast_w < TOP_BAR_TOAST_ROOM do toast.icon, toast.icon_letter = {}, {}
		toast.x = toast_x
		toast.y = pill_y + (pill_h - toast.theme.height) * 0.5
		toast.max_width = avail_toast_w
		if avail_toast_w >= 48 do _gui_host_build_toast(h, toast)
	}

	// Unified Single Popup Pill (avatars + count + inline New Popup when count > 0).
	chips_opacity := pill.alpha * (UNFOCUSED_OPACITY if pill.dimmed else 1)
	popup_avail_w := max(f32(48), popup_right_x - max(tb_res.left_end_x, h.toast_right) - TOP_BAR_GAP)
	if popup_right_x - tb_res.left_end_x - TOP_BAR_GAP >= popup_w {
		popup_avail_w = max(popup_avail_w, popup_w)
	}
	popup_clicked, stack_clicked, add_clicked := popup_chips_build_unified(
		&h.ui, &chips, popup_right_x, pill_y, pill_h, popup_avail_w, chips_opacity, compact_empty,
	)
	if popup_clicked.kind != .None {
		h.top_bar_popover = .None
		top_bar_bg_select_reset(&h.top_bar_bg_sel)
		h.popup_open = popup_clicked
		gui.invalidate(&h.ui)
	}
	if stack_clicked {
		h.top_bar_popover = .None if h.top_bar_popover == .Popups else .Popups
		top_bar_bg_select_reset(&h.top_bar_bg_sel)
		gui.invalidate(&h.ui)
	}
	if add_clicked {
		h.top_bar_popover = .None
		top_bar_bg_select_reset(&h.top_bar_bg_sel)
		h.popup_new_clicked = true
	}
	if tb_res.bg_clicked {
		h.top_bar_popover = .None if h.top_bar_popover == .Background else .Background
		top_bar_bg_select_reset(&h.top_bar_bg_sel)
		h.top_bar_bg_sel.scroll_y = 0
		gui.invalidate(&h.ui)
	}

	// Render active floating popover (Popup Picker or Background Sessions) unless a dialog/peek covers it.
	if h.top_bar_popover != .None && !_gui_host_hard_covered(h) {
		home := h.overview.home if h.overview != nil else ""
		top_bar_popover_build(
			&h.ui, h.top_bar_popover, h.size, pill.bar_h, pill_y, pill_h,
			popup_right_x, &chips, h.session_reg, &h.icons, &h.top_bar_bg_sel, home, &tb_res,
		)
	}

	_gui_host_cut_popups(h, tb_res.popover_rect)

	// Close popover on dismiss or any navigation action.
	if tb_res.popover_dismissed || tb_res.select_group_id != 0 || tb_res.select_ungrouped ||
		tb_res.active_group_clicked || tb_res.new_group_clicked || tb_res.select_tab_id != 0 ||
		tb_res.close_tab_id != 0 || tb_res.new_tab_clicked || tb_res.tab_overflow_clicked ||
		tb_res.overview_clicked ||
		tb_res.popup_toggle.kind != .None || tb_res.popup_close.kind != .None || tb_res.popup_new_clicked ||
		tb_res.popups_open_overview || tb_res.bg_open_overview ||
		tb_res.bg_peek_id != 0 || tb_res.bg_attach_id != 0 || tb_res.bg_kill_count > 0 {
		if h.top_bar_popover != .None {
			h.top_bar_popover = .None
			top_bar_bg_select_reset(&h.top_bar_bg_sel)
			gui.invalidate(&h.ui)
		}
	}

	// Preserve latest layout geometry and merge pending actions into h.top_bar_res.
	h.top_bar_res.left_pill_rect = tb_res.left_pill_rect
	h.top_bar_res.tab_strip_rect = tb_res.tab_strip_rect
	h.top_bar_res.left_end_x = tb_res.left_end_x
	h.top_bar_res.global_left_x = tb_res.global_left_x
	if tb_res.select_group_id != 0      do h.top_bar_res.select_group_id = tb_res.select_group_id
	if tb_res.select_ungrouped          do h.top_bar_res.select_ungrouped = true
	if tb_res.active_group_clicked      do h.top_bar_res.active_group_clicked = true
	if tb_res.new_group_clicked         do h.top_bar_res.new_group_clicked = true
	if tb_res.select_tab_id != 0        do h.top_bar_res.select_tab_id = tb_res.select_tab_id
	if tb_res.close_tab_id != 0         do h.top_bar_res.close_tab_id = tb_res.close_tab_id
	if tb_res.new_tab_clicked           do h.top_bar_res.new_tab_clicked = true
	if tb_res.tab_overflow_clicked      do h.top_bar_res.tab_overflow_clicked = true
	if tb_res.tab_menu_tab_id != 0 {
		h.top_bar_res.tab_menu_tab_id = tb_res.tab_menu_tab_id
		h.top_bar_res.tab_menu_pos = tb_res.tab_menu_pos
	}
	if tb_res.group_menu_id != 0 {
		h.top_bar_res.group_menu_id = tb_res.group_menu_id
		h.top_bar_res.group_menu_pos = tb_res.group_menu_pos
	}
	if tb_res.move_tab_id != 0 {
		h.top_bar_res.move_tab_id = tb_res.move_tab_id
		h.top_bar_res.move_tab_beside_id = tb_res.move_tab_beside_id
		h.top_bar_res.move_tab_after = tb_res.move_tab_after
	}
	if tb_res.move_group_id != 0 {
		h.top_bar_res.move_group_id = tb_res.move_group_id
		h.top_bar_res.move_group_beside_id = tb_res.move_group_beside_id
		h.top_bar_res.move_group_after = tb_res.move_group_after
	}
	if tb_res.overview_clicked          do h.top_bar_res.overview_clicked = true
	if tb_res.popup_toggle.kind != .None do h.top_bar_res.popup_toggle = tb_res.popup_toggle
	if tb_res.popup_close.kind != .None  do h.top_bar_res.popup_close = tb_res.popup_close
	if tb_res.popup_new_clicked         do h.top_bar_res.popup_new_clicked = true
	if tb_res.popups_open_overview      do h.top_bar_res.popups_open_overview = true
	if tb_res.bg_open_overview          do h.top_bar_res.bg_open_overview = true
	if tb_res.bg_peek_id != 0 {
		h.top_bar_res.bg_peek_id = tb_res.bg_peek_id
		h.top_bar_res.bg_peek_peer = tb_res.bg_peek_peer
	}
	if tb_res.bg_attach_id != 0 {
		h.top_bar_res.bg_attach_id = tb_res.bg_attach_id
		h.top_bar_res.bg_attach_peer = tb_res.bg_attach_peer
	}
	if tb_res.bg_kill_count > 0 {
		h.top_bar_res.bg_kill_ids = tb_res.bg_kill_ids
		h.top_bar_res.bg_kill_count = tb_res.bg_kill_count
	}
}

@(private = "file")
_gui_host_popup_chips_sync :: proc(h: ^Gui_Host_State) {
	view: Popup_Chips_View = ---
	popup_chips_view(&view, h.tabs, h.mux, &h.icons)
	sig := popup_chips_sig(&view)
	if sig != h.popup_chips_sig {
		h.popup_chips_sig = sig
		gui.invalidate(&h.ui)
	}
}

// _gui_host_zoom_pill returns the Zoom Pill's inputs; their texts are in the two buffers.
@(private = "file")
_gui_host_zoom_pill :: proc(
	h: ^Gui_Host_State,
	name_buf: ^[ZOOM_NAME_BYTES]u8,
	shortcut_buf: ^[64]u8,
) -> (view: Zoom_Pill_View, shortcut: string, ok: bool) {
	if h.overview_shown || h.tabs == nil || h.mux == nil do return
	view = zoom_pill_view(h.tabs, h.mux, h.density, name_buf) or_return
	path_buf: [3]km_pkg.Scope
	path := term_focus_path(term_focused_in_alt_screen(h.mux), &path_buf)
	return view, term_action_label(h.term_km, .Pane_Toggle_Zoom, path, TERM_HOST_PLATFORM, shortcut_buf[:]), true
}

@(private = "file")
_gui_host_build_zoom_pill :: proc(h: ^Gui_Host_State) {
	name_buf: [ZOOM_NAME_BYTES]u8
	shortcut_buf: [64]u8
	view, shortcut, ok := _gui_host_zoom_pill(h, &name_buf, &shortcut_buf)
	if !ok do return
	res := gui_zoom_pill_build(&h.ui, view.pane, view.pane_count, shortcut, view.hidden)
	if res != {} do h.zoom_res = res
}

// _gui_host_zoom_lift is how far the Zoom Pill pushes up what shares its corner: the bottom
// right one of the pane it is on.
@(private = "file")
_gui_host_zoom_lift :: proc(h: ^Gui_Host_State, corner: gui_widgets.Corner) -> f32 {
	if corner != .Bottom_Right do return 0
	name_buf: [ZOOM_NAME_BYTES]u8
	shortcut_buf: [64]u8
	_, _, zoomed := _gui_host_zoom_pill(h, &name_buf, &shortcut_buf)
	return ZOOM_PILL_H + CORNER_STACK_GAP if zoomed else 0
}

// _gui_host_search_popup_pill returns the focused popup's close/minimize pill rect (logical px),
// or zero when the focused pane is not a framed floating popup.
@(private = "file")
_gui_host_search_popup_pill :: proc(h: ^Gui_Host_State) -> gui.Layout_Rect {
	if h.mux == nil do return {}
	pane := mux_feat.multiplexer_get_focused_pane(h.mux)
	if pane == nil || !pane.is_floating do return {}
	props, ok := surface_view_chrome_props(pane, h.density)
	if !ok do return {}
	return gui_widgets.panel_pill_rect(&h.ui, props)
}

// _gui_host_search_place is the corner of the Find bar, that of the searched pane, and its lift.
@(private = "file")
_gui_host_search_place :: proc(h: ^Gui_Host_State) -> (corner: gui_widgets.Corner, lift: f32) {
	wanted := Status_Corner.Hidden // without a pane: the default
	if h.mux != nil {
		if pane := mux_feat.multiplexer_get_focused_pane(h.mux); pane != nil && pane.session != nil {
			wanted = status_corner_of_session(h.config, pane.session)
		}
	}
	corner = status_corner_anchor(h.config, wanted)
	return corner, _gui_host_zoom_lift(h, corner)
}

@(private = "file")
_gui_host_dialog_active :: proc(h: ^Gui_Host_State) -> bool {
	if h.quit != nil && modal_anim_shown(h.quit.dialog.anim) do return true
	if h.takeover != nil && modal_anim_shown(h.takeover.anim) do return true
	if h.settings != nil && settings_visible(h.settings) do return true
	if h.cmd_center != nil && (h.cmd_center.visible || h.cmd_center.closing) do return true
	return false
}

// gui_host_peek_in_front: a peek is open with no dialog over it. Its terminal then has the
// keys, and the pointer while it is on it; it is drawn above the gui.
gui_host_peek_in_front :: proc(h: ^Gui_Host_State) -> bool {
	return h.peek != nil && h.peek.active && !_gui_host_dialog_active(h)
}

@(private = "file")
_gui_host_dialog_sig :: proc(h: ^Gui_Host_State) -> u64 {
	mix :: proc(p, v: u64) -> u64 { return (p ~ v) * 0x100000001B3 }
	p: u64 = 0xCBF29CE484222325
	if h.quit != nil && modal_anim_shown(h.quit.dialog.anim) {
		p = mix(p, 1)
		p = mix(p, u64(transmute(u32)(h.quit.dialog.anim.t)))
		p = mix(p, u64(h.quit.dialog.selected))
		p = mix(p, u64(h.quit.count))
		p = mix(p, u64(h.quit.kind))
		for i in 0 ..< h.quit.count {
			p = mix(p, u64(h.quit.candidates[i].id))
			p = mix(p, u64(1 if h.quit.candidates[i].keep else 0))
			p = mix(p, program_avatar_hash(quit_candidate_avatar(h.quit.candidates[i].id, h.mux, &h.icons, h.session_reg)))
		}
	}
	if h.takeover != nil && modal_anim_shown(h.takeover.anim) {
		p = mix(p, 2)
		p = mix(p, u64(transmute(u32)(h.takeover.anim.t)))
		p = mix(p, u64(h.takeover.owner_len))
		for b in h.takeover.owner_buf[:h.takeover.owner_len] do p = mix(p, u64(b))
	}
	if h.settings != nil && settings_visible(h.settings) {
		p = mix(p, 3)
		p = mix(p, (u64(1 if h.settings.open else 0)) | (u64(2 if h.settings.closing else 0)) | (u64(h.settings.active_section) << 2))
		p = mix(p, u64(transmute(u32)(h.settings.anim.t)))
		if h.config != nil {
			p = mix(p, u64(h.config.status_corner_default) << 8 | u64(h.config.status_corner_programs.count))
			p = mix(p, u64(h.config.program_icons_cfg.count) << 16 | u64(h.icons.user_count))
			p = mix(p, h.icons.user_cfg_hash)
			p = mix(p, u64(transmute(u32)(h.config.font.size)))
			p = mix(p, u64(config_resolve_theme_mode(h.config)) << 24 | u64(core_theme.active_scheme) << 28)
		}
	}
	return p
}

@(private = "file")
_gui_host_dialog_sync :: proc(h: ^Gui_Host_State) {
	sig := _gui_host_dialog_sig(h)
	if sig != h.dialog_sig {
		h.dialog_sig = sig
		gui.invalidate(&h.ui)
	}
}

@(private = "file")
_gui_host_search_sync :: proc(h: ^Gui_Host_State) {
	mix :: proc(p, v: u64) -> u64 { return (p ~ v) * 0x100000001B3 }
	p: u64 = 0xCBF29CE484222325
	if h.search != nil && h.search.active {
		p = mix(p, 1)
		p = mix(p, u64(1 if h.search.has_match else 0))
		p = mix(p, u64(h.search.match_index) << 32 | u64(h.search.match_count))
		p = mix(p, u64(1 if h.search.focus_requested else 0))
		corner, lift := _gui_host_search_place(h)
		p = mix(p, u64(corner) << 32 | u64(transmute(u32)(lift)))
		popup_pill := _gui_host_search_popup_pill(h)
		for v in ([?]f32{popup_pill.x, popup_pill.y, popup_pill.w, popup_pill.h}) {
			p = mix(p, u64(transmute(u32)(v)))
		}
		for b in h.search.query_buf do p = mix(p, u64(b))
	}
	if p != h.search_sig {
		h.search_sig = p
		gui.invalidate(&h.ui)
	}
}

@(private = "file")
_gui_host_pane_chrome_sync :: proc(h: ^Gui_Host_State) {
	mix :: proc(p, v: u64) -> u64 { return (p ~ v) * 0x100000001B3 }
	p: u64 = 0xCBF29CE484222325
	if h.mux != nil {
		notice := h.automation_notice^ if h.automation_notice != nil else Automation_Notice{}
		popup_target := popup_target_opacity(h.mux, h.peek != nil && h.peek.active)
		p = mix(p, u64(transmute(u32)(popup_target)))
		for &pane in h.mux.panes {
			if pane.rect[2] <= 0 || pane.rect[3] <= 0 do continue
			if pane.is_floating {
				if fp, ok := surface_view_chrome_props(&pane, h.density); ok {
					p = mix(p, u64(pane.id))
					p = mix(p, u64(pane.z)) // the order of the frames
					p = mix(p, u64(1 if fp.modal else 0) | u64(1 if fp.no_resize else 0) << 1)
					p = mix(p, u64(fp.progress_mode) << 32 | u64(fp.progress_color)) // progress and the status word follow the mode
					p = mix(p, u64(fp.theme.bg)) // a program can change it
					p = mix(p, u64(len(fp.title)))
					for b in transmute([]u8)fp.title do p = mix(p, u64(b))
					for v in ([?]f32{fp.content_rect.x, fp.content_rect.y, fp.content_rect.w, fp.content_rect.h}) {
						p = mix(p, u64(transmute(u32)(v)))
					}
				}
			}
			if pane.session != nil {
				lost := h.clients != nil && client_feat.client_set_lost(h.clients, pane.session)
				owner, pass := sess_feat.session_controller(pane.session)
				active_notice := automation_notice_active(notice, pane.session)
				if lost || len(owner) > 0 || active_notice {
					p = mix(p, u64(pane.id) | (u64(1) << 32))
					p = mix(p, (u64(1 if lost else 0) << 2) | (u64(1 if pass else 0) << 1) | u64(1 if active_notice else 0))
					if active_notice do p = mix(p, u64(notice.kind))
					for v in pane.rect do p = mix(p, u64(transmute(u32)(v)))
					for b in owner do p = mix(p, u64(b))
				}
				status := pane_status(&pane)
				if lost || len(owner) > 0 || active_notice || status.kind != .None {
					p = mix(p, u64(pane.id) | (u64(6) << 32))
					p = mix(p, u64(status_corner_of_session(h.config, pane.session)))
					p = mix(p, u64(status.kind) << 40 | u64(status.percent) << 32 | u64(u32(status.exit_code)))
					p = mix(p, u64(1 if pane.is_focused else 0)) // the Find bar takes the focused pane's pill away
					for v in pane.rect do p = mix(p, u64(transmute(u32)(v)))
				}
				g, _, parser := sess_feat.session_pane_parts(pane.session, pane.surface_id)
				scroll_off := sess_feat.session_pane_scroll_offset(pane.session, pane.surface_id)
				if g != nil && scroll_off != nil && g.history_count > 0 {
					p = mix(p, u64(pane.id) | (u64(2) << 32))
					p = mix(p, u64(g.history_count))
					p = mix(p, u64(scroll_off^))
					p = mix(p, u64(g.row_count))
				}
				if !pane.is_focused && parser != nil && parser.cursor.visible {
					p = mix(p, u64(pane.id) | (u64(3) << 32))
					p = mix(p, u64(parser.cursor.col))
					p = mix(p, u64(parser.cursor.row))
					p = mix(p, u64(parser.cursor.shape))
					if scroll_off != nil do p = mix(p, u64(scroll_off^))
				}
			}
		}
	}
	if h.mouse != nil {
		p = mix(p, u64(h.mouse.hovered_scrollbar))
		p = mix(p, u64(h.mouse.scrollbar_pane_id))
		p = mix(p, u64(uintptr(h.mouse.hovered_split_node)))
		p = mix(p, u64(uintptr(h.mouse.drag_split_node)))
	}
	if h.divider_anim != nil && h.divider_anim.alpha > 0.005 {
		p = mix(p, u64(uintptr(h.divider_anim.active_node)))
		p = mix(p, u64(transmute(u32)(h.divider_anim.current_pos)))
		p = mix(p, u64(transmute(u32)(h.divider_anim.alpha)))
		p = mix(p, u64(transmute(u32)(h.divider_anim.stretch)))
	}
	if h.drop_effect != nil && h.drop_effect.enabled && drop_effect_is_active(h.drop_effect) {
		p = mix(p, u64(1 if h.drop_effect.is_dragging else 0) | (u64(1 if h.drop_effect.is_exiting else 0) << 1))
		p = mix(p, u64(transmute(u32)(h.drop_effect.exit_fade_t)))
		for v in h.drop_effect.target_rect do p = mix(p, u64(transmute(u32)(v)))
	}
	name_buf: [ZOOM_NAME_BYTES]u8
	shortcut_buf: [64]u8
	if view, shortcut, ok := _gui_host_zoom_pill(h, &name_buf, &shortcut_buf); ok {
		p = mix(p, u64(4) << 32)
		p = mix(p, u64(h.mux.zoomed_pane_id))
		p = mix(p, u64(view.pane_count))
		for v in ([?]f32{view.pane.x, view.pane.y, view.pane.w, view.pane.h}) do p = mix(p, u64(transmute(u32)(v)))
		for b in transmute([]u8)shortcut do p = mix(p, u64(b))
		if hidden, has_hidden := view.hidden.?; has_hidden {
			p = mix(p, u64(hidden.pane_id) | (u64(5) << 32))
			p = mix(p, u64(hidden.status_color))
			for b in transmute([]u8)hidden.name do p = mix(p, u64(b))
		}
	}
	if hovered_pane := _gui_host_hovered_tiled_pane(h); hovered_pane != 0 {
		p = mix(p, u64(hovered_pane) | (u64(7) << 32))
	}
	if h.status_drag_pane != 0 {
		p = mix(p, u64(h.status_drag_pane) | (u64(9) << 32))
	}
	if h.pane_notice.pane_id != 0 {
		p = mix(p, u64(h.pane_notice.pane_id) | (u64(8) << 32))
		p = mix(p, u64(h.pane_notice.seq))
	}
	if h.ime != nil && h.ime.active && h.ime.len > 0 {
		p = mix(p, u64(10) << 32 | u64(h.ime.len))
		p = mix(p, u64(h.ime.start) << 16 | u64(h.ime.length))
		for b in h.ime.buf[:h.ime.len] do p = mix(p, u64(b))
	}
	if p != h.pane_chrome_sig {
		h.pane_chrome_sig = p
		gui.invalidate(&h.ui)
	}
}

// gui_host_popup_opacity returns the current animated opacity for floating popups (1.0 when uninitialized).
gui_host_popup_opacity :: proc(h: ^Gui_Host_State) -> f32 {
	if h == nil || !h.popup_opacity_anim.has_init do return 1.0
	return clamp(h.popup_opacity, f32(0.0), f32(1.0))
}

POPUP_CUTS_MAX :: 4 // a top bar popover, Command Search, the quit and the takeover dialog

// Popup_Cuts is where the popups' terminals, which are drawn above the gui, must leave it
// visible: the gui's panels that lie in front of the popups, in physical pixels.
Popup_Cuts :: struct {
	rects: [POPUP_CUTS_MAX][4]f32,
	count: int,
}

@(private = "file")
_gui_host_cut_popups :: proc(h: ^Gui_Host_State, r: gui.Layout_Rect) {
	if r.w <= 0 || r.h <= 0 do return
	assert(h.popup_cuts.count < POPUP_CUTS_MAX)
	h.popup_cuts.rects[h.popup_cuts.count] = [4]f32{r.x, r.y, r.w, r.h} * h.density
	h.popup_cuts.count += 1
}

// gui_host_popup_dim is how much a modal's scrim takes from what lies behind it, 0 without a
// modal. The scrim is in the gui, below the popups' terminals, so they fade by it themselves.
gui_host_popup_dim :: proc(h: ^Gui_Host_State) -> f32 {
	shown: f32
	if h.quit != nil && modal_anim_shown(h.quit.dialog.anim) do shown = max(shown, modal_anim_opacity(h.quit.dialog.anim))
	if h.takeover != nil && modal_anim_shown(h.takeover.anim) do shown = max(shown, modal_anim_opacity(h.takeover.anim))
	if h.cmd_center != nil && (h.cmd_center.visible || h.cmd_center.closing) do shown = max(shown, clamp(chrome_modal_ease(h.cmd_center.anim_t), 0, 1))
	return shown * f32(term_palette().scrim & 0xFF) / 255
}

@(private = "file")
_gui_host_build_pane_chrome :: proc(h: ^Gui_Host_State) {
	if h.mux == nil do return
	target_op := popup_target_opacity(h.mux, h.peek != nil && h.peek.active)
	h.popup_opacity = popup_opacity_step(&h.popup_opacity_anim, &h.ui, gui.frame_time(&h.ui), target_op)
	path_buf: [3]km_pkg.Scope
	key_path := term_focus_path(term_focused_in_alt_screen(h.mux), &path_buf)
	takeover_lbl_buf: [64]u8
	takeover_shortcut := term_action_label(h.term_km, .Automation_Takeover, key_path, TERM_HOST_PLATFORM, takeover_lbl_buf[:])

	hovered_now := _gui_host_hovered_tiled_pane(h)
	anim_pane, anim_t := pane_hover_anim_step(&h.pane_hover_anim, &h.ui, gui.frame_time(&h.ui), hovered_now)
	for &pane in h.mux.panes {
		if pane.is_floating || pane.rect[2] <= 0 || pane.rect[3] <= 0 do continue
		banner := _gui_host_build_pane_banner(h, &pane, takeover_shortcut)
		show_hover := pane.id == anim_pane || pane.id == h.status_drag_pane
		ht: f32 = 1 if pane.id == h.status_drag_pane else anim_t
		_gui_host_build_pane_status(h, &pane, banner, show_hover, ht)
	}
	// Back to front, like their terminals. Suppress a back popup's floating header
	// pill when a front popup completely covers its body or overlaps its pill.
	ordered: [mux_feat.MAX_FLOATING_ORDER]^mux_feat.Pane_Entry
	count := mux_feat.multiplexer_floating_pane_order(h.mux, ordered[:])
	for pane, idx in ordered[:count] {
		hide_pill := _gui_host_popup_pill_occluded(h, ordered[:count], idx)
		_gui_host_build_popup_frame(h, pane, hide_pill)
		_ = _gui_host_build_pane_banner(h, pane, takeover_shortcut)
	}
	gui_ime_preedit_build(&h.ui, h.ime, h.layout, h.mux, h.density)
}

@(private = "file")
_gui_host_popup_pill_occluded :: proc(h: ^Gui_Host_State, ordered: []^mux_feat.Pane_Entry, idx: int) -> bool {
	if idx + 1 >= len(ordered) do return false
	back := ordered[idx]
	bp, ok := surface_view_chrome_props(back, h.density)
	if !ok do return false
	back_pill := gui_widgets.panel_pill_rect(&h.ui, bp)
	for j in idx + 1 ..< len(ordered) {
		front := ordered[j]
		fp, fok := surface_view_chrome_props(front, h.density)
		if !fok do continue
		fc := fp.content_rect
		// Front popup completely covers back popup's content body.
		covers_body := fc.x <= bp.content_rect.x + 2 && fc.y <= bp.content_rect.y + 2 &&
			fc.x + fc.w >= bp.content_rect.x + bp.content_rect.w - 2 &&
			fc.y + fc.h >= bp.content_rect.y + bp.content_rect.h - 2
		if covers_body do return true
		// Front popup's card or pill overlaps back popup's pill.
		front_pill := gui_widgets.panel_pill_rect(&h.ui, fp)
		rects_overlap :: proc "contextless" (a, b: gui.Layout_Rect) -> bool {
			return a.w > 0 && a.h > 0 && b.w > 0 && b.h > 0 &&
				a.x < b.x + b.w && a.x + a.w > b.x && a.y < b.y + b.h && a.y + a.h > b.y
		}
		if rects_overlap(back_pill, fc) || rects_overlap(back_pill, front_pill) do return true
	}
	return false
}

// _gui_host_hovered_tiled_pane is the tiled pane under the pointer, or 0 when overlays/popups
// cover tiled panes or a split/scrollbar drag is in progress.
@(private = "file")
_gui_host_hovered_tiled_pane :: proc(h: ^Gui_Host_State) -> u32 {
	if h == nil || h.mux == nil || _gui_host_top_bar_covered(h) || !_gui_host_window_focused(h) do return 0
	if h.cmd_center != nil && (h.cmd_center.visible || h.cmd_center.closing) do return 0
	if h.mouse != nil && (h.mouse.drag_split_node != nil || h.mouse.scrollbar_pane_id != 0) do return 0
	for &fp in h.mux.panes {
		if fp.is_floating && !fp.is_minimized && fp.rect[2] > 0 && fp.rect[3] > 0 do return 0
	}
	pos := h.pointer_pos
	inv := 1 / max(h.density, 1)
	for &pane in h.mux.panes {
		if pane.is_floating || pane.surface_id != 0 || pane.rect[2] <= 0 || pane.rect[3] <= 0 do continue
		r := pane.rect * inv
		if pos.x >= r[0] && pos.x < r[0] + r[2] && pos.y >= r[1] && pos.y < r[1] + r[3] {
			return pane.id
		}
	}
	return 0
}

// _gui_host_pane_notice is the active notification for pane_id, nil once it expired or ended.
@(private = "file")
_gui_host_pane_notice :: proc(h: ^Gui_Host_State, pane_id: u32) -> ^Pane_Notice {
	if h.pane_notice.pane_id == 0 || h.pane_notice.pane_id != pane_id do return nil
	now := gui.frame_time(&h.ui)
	if now < h.pane_notice.until {
		gui.request_wake(&h.ui, h.pane_notice.until)
		return &h.pane_notice
	}
	h.pane_notice.pane_id = 0
	return nil
}

// _gui_host_can_change_to_popup is true when the active tab has at least two tiled panes.
@(private = "file")
_gui_host_can_change_to_popup :: proc(h: ^Gui_Host_State) -> bool {
	if h.tabs == nil do return false
	_, tab := tabs_feat.tabs_manager_get_active(h.tabs)
	return tab != nil && tab.split_tree != nil && tab.split_tree.kind != .Leaf
}

// _gui_host_build_pane_status draws the status, notification, and hover buttons of a tiled pane.
// banner is the banner in the same corner, without a size when there is none.
@(private = "file")
_gui_host_build_pane_status :: proc(h: ^Gui_Host_State, pane: ^mux_feat.Pane_Entry, banner: gui.Layout_Rect, hovered: bool, hover_t: f32) {
	status := pane_status(pane)
	notice := _gui_host_pane_notice(h, pane.id)
	if status.kind == .None && notice == nil && !hovered do return
	wanted := status_corner_of_session(h.config, pane.session)
	corner := status_corner_anchor(h.config, wanted)
	searched := h.search != nil && h.search.active && pane.is_focused // the Find bar is in the pill's place
	lift := _gui_host_zoom_lift(h, corner) if pane.id == h.mux.zoomed_pane_id else 0
	if banner.h > 0 do lift += banner.h + CORNER_STACK_GAP

	inv := 1 / max(h.density, 1)
	rect := pane.rect * inv
	radius := h.layout.metrics.border_radius * inv if h.layout != nil else 0
	res, hover_action, showing_notice := gui_pane_status_build(
		&h.ui, {rect[0], rect[1], rect[2], rect[3]}, radius, status,
		corner, wanted != .Hidden, lift, key = u64(pane.id),
		notice = notice, hovered = hovered, hover_t = hover_t,
		can_change_to_popup = _gui_host_can_change_to_popup(h),
		show_container = !searched,
	)
	if res.dragging do h.status_drag_pane = pane.id
	else if h.status_drag_pane == pane.id do h.status_drag_pane = 0
	if res.dropped do h.status_drop = {pane.id, res.target}
	if res.clicked && showing_notice do h.pane_notice.pane_id = 0
	if hover_action != .None do h.pane_hover_action = {pane.id, hover_action}
}

@(private = "file")
_gui_host_build_popup_frame :: proc(h: ^Gui_Host_State, pane: ^mux_feat.Pane_Entry, hide_pill: bool = false) {
	props, ok := surface_view_chrome_props(pane, h.density, gui_host_popup_opacity(h))
	if !ok do return
	props.hide_pill = hide_pill
	if h.layout != nil {
		// The dimmed area is the tab's: the top bar with the chips stays clear.
		area := layout_compute_content_area(h.layout) / max(1, h.density)
		props.scrim_rect = {area[0], area[1], area[2], area[3]}
	}
	res := gui_widgets.panel(&h.ui, props, key = u64(pane.id))
	if res.close_clicked do h.popup_close = pane.id
	if res.minimize_clicked || res.scrim_clicked do h.popup_minimize = pane.id
	if res.maximize_toggled do h.popup_maximize = pane.id
	_gui_host_popup_drag(h, &h.popup_drag, &h.popup_held, pane.id, res.dragged, res.drag_delta)
	_gui_host_popup_drag(h, &h.popup_resize, &h.popup_sizing, pane.id, res.resized, res.resize_delta)
}

// _gui_host_popup_drag adds what a frame's panel said about one of its handles to drag. held is
// the pane whose handle the button is down on.
@(private = "file")
_gui_host_popup_drag :: proc(h: ^Gui_Host_State, drag: ^Popup_Drag, held: ^u32, pane_id: u32, dragged: bool, delta: [2]f32) {
	if dragged {
		if held^ != pane_id do drag^ = {pane_id = pane_id, started = true}
		drag.pane_id = pane_id
		drag.delta += delta
		held^ = pane_id if gui.mouse_down(&h.ui) else 0
	} else if held^ == pane_id {
		held^ = 0
	}
}

@(private = "file")
_gui_host_build_pane_banner :: proc(h: ^Gui_Host_State, pane: ^mux_feat.Pane_Entry, takeover_shortcut: string) -> (box: gui.Layout_Rect) {
	if pane.session == nil do return
	corner := status_corner_anchor(h.config, status_corner_of_session(h.config, pane.session))
	lift := _gui_host_zoom_lift(h, corner) if pane.id == h.mux.zoomed_pane_id else 0
	notice := h.automation_notice^ if h.automation_notice != nil else Automation_Notice{}
	text_buf: [192]u8
	if h.clients != nil && client_feat.client_set_lost(h.clients, pane.session) {
		_, peer := client_feat.client_set_session(h.clients, pane.session)
		one := [1]Peer_Lost_Pane{{pane.session, peer}}
		if lprops, lok := peer_lost_banner_props(pane, one[:], h.density, &text_buf); lok {
			lprops.corner, lprops.lift = corner, lift
			box, _ = gui_widgets.banner(&h.ui, lprops, key = u64(pane.id))
		}
	} else {
		notice_kind: Maybe(Automation_Notice_Kind) = notice.kind if automation_notice_active(notice, pane.session) else nil
		if bprops, bok := automation_banner_props(pane, notice_kind, h.density, &text_buf, takeover_shortcut, corner); bok {
			bprops.lift = lift
			clicked := false
			box, _ = gui_widgets.banner(&h.ui, bprops, key = u64(pane.id), clicked = &clicked)
			if clicked do h.banner_takeover = true
		}
	}
	return box
}

@(private = "file")
_gui_host_cc_sync :: proc(h: ^Gui_Host_State) {
	mix :: proc(p, v: u64) -> u64 { return (p ~ v) * 0x100000001B3 }
	p: u64 = 0xCBF29CE484222325
	if h.cmd_center != nil && (h.cmd_center.visible || h.cmd_center.closing) {
		p = mix(p, 1)
		p = mix(p, u64(transmute(u32)(h.cmd_center.anim_t)))
		p = mix(p, u64(h.cmd_center.selected_idx))
		p = mix(p, u64(h.cmd_center.row_count))
		p = mix(p, u64(1 if h.cmd_center.focus_requested else 0))
		for b in h.cmd_center.query_buf do p = mix(p, u64(b))
	}
	if p != h.cc_sig {
		h.cc_sig = p
		gui.invalidate(&h.ui)
	}
}

// _gui_host_build is Term's gui tree.
@(private = "file")
_gui_host_build :: proc(h: ^Gui_Host_State) {
	h.popup_cuts = {} // filled again by the panels below
	if !h.overview_shown {
		gui_pane_overlays_build(&h.ui, h.layout, h.tabs, h.mux, h.mouse, h.divider_anim, h.drop_effect, h.density)
		_gui_host_build_pane_chrome(h)
		_gui_host_build_zoom_pill(h)
	} else {
		overview_build(&h.ui, h.overview)
	}
	if props, ok := identity_pill_view_props(h.layout, h.tabs, h.density, h.pill_hover, _gui_host_window_focused(h), h.mux, h.clients); ok {
		if h.overview_shown {
			strip := gui.Style {
				position = .Absolute,
				inset    = {left = gui.px(0), top = gui.px(props.offset_y)},
				width    = gui.px(props.screen_w),
				height   = gui.px(props.bar_h),
			}
			gui.node_open(&h.ui, "top_bar_strip", strip, {bg = term_window_bg_color(), opacity = clamp(props.alpha, f32(0), f32(1))})
			gui.node_close(&h.ui)
		}
		_gui_host_build_top_bar(h, props)
	} else {
		h.pill = {}
		h.pill_hover = .None
	}
	h.search_rect = {}
	if !h.overview_shown && h.search != nil && h.search.active {
		top_y := f32(0)
		if h.layout != nil && !layout_bar_auto_hides(h.layout) && h.density > 0 {
			top_y = h.layout.metrics.top_bar_height / h.density
		}
		corner, lift := _gui_host_search_place(h)
		popup_pill := _gui_host_search_popup_pill(h)
		if sres, sshown := gui_search_bar_build(&h.ui, h.search, top_y, corner, lift, popup_pill); sshown {
			if _, _, max_w, beside := search_bar_beside_placement(h.size.x, popup_pill); beside {
				// Record conservative search band rect beside the pill for lower-popup cutout.
				right_edge := popup_pill.x - SEARCH_POPUP_GAP
				bar_w := min(max_w, f32(312))
				h.search_rect = {right_edge - bar_w, popup_pill.y, bar_w, SEARCH_BAR_H}
			}
			if sres.changed || sres.submit_next || sres.submit_prev || sres.close {
				h.search_res = sres
				h.search_has_res = true
			}
		}
	}
	gui_peek_build(&h.ui, h.peek, h.layout, h.mux, h.mouse, h.density)
	if h.cmd_center != nil && (h.cmd_center.visible || h.cmd_center.closing) {
		path_buf: [3]km_pkg.Scope
		key_path := term_focus_path(term_focused_in_alt_screen(h.mux), &path_buf)
		if cres, cshown := gui_command_center_build(&h.ui, h.cmd_center, h.term_km, key_path, TERM_HOST_PLATFORM); cshown {
			_gui_host_cut_popups(h, cres.panel_rect)
			if cres.query_changed || cres.activated || cres.nav_delta != 0 || cres.esc_pressed || cres.scrim_clicked {
				h.cc_res = cres
				h.cc_has_res = true
			}
		}
	}
	if qres, qshown := gui_quit_dialog_build(&h.ui, h.quit, h.mux, &h.icons, h.tabs, h.session_reg); qshown {
		_gui_host_cut_popups(h, qres.panel_rect)
		if qres.clicked || qres.row_clicked || qres.nav_delta != 0 || qres.space_pressed || qres.esc_pressed {
			h.quit_res = qres
			h.quit_has_res = true
		}
	}
	if tres, tshown := gui_takeover_dialog_build(&h.ui, h.takeover); tshown {
		_gui_host_cut_popups(h, tres.panel_rect)
		if tres.clicked || tres.esc_pressed {
			h.takeover_res = tres
			h.takeover_has_res = true
		}
	}
	if sres, sshown := gui_settings_build(&h.ui, h.settings, h.config, &h.icons); sshown {
		if sres.close || sres.section_changed || sres.row_id != 0 {
			h.settings_res = sres
			h.settings_has_res = true
		}
	}
	if h.water_shown {
		window := gui.Style {
			position = .Absolute,
			width    = gui.pct(100),
			height   = gui.pct(100),
		}
		gui.node_open(&h.ui, "water", window, {custom = GUI_CUSTOM_WATER})
		gui.node_close(&h.ui)
	}
}

// gui_host_frame_done takes over what a finished gui frame leaves for the host.
gui_host_frame_done :: proc(h: ^Gui_Host_State) {
	h.blurring = false
	// What was under the pointer may be gone.
	if h.buttons == {} && !_over_gui(h, gui.mouse_pos(&h.ui)) {
		pos := gui.mouse_pos(&h.ui)
		if !gui_pill_contains(&h.pill, pos.x, pos.y) do h.pointer_inside = false
	}

	ROOT_NODE :: u32(0)
	for event in gui.node_events(&h.ui, ROOT_NODE) {
		command := event.(km_pkg.Command) or_continue
		action := command_to_action(command) or_continue
		// A modal (or Overview) keeps shortcuts from Term, except Settings (always reachable),
		// Overview's own shortcuts, and Cmd+K toggling the open Overview action menu closed.
		modal_now := gui.modal_active(&h.ui)
		toggle_ov_menu := h.overview_shown && h.overview != nil && h.overview.menu.open && action == .Overview_Actions
		if (modal_now || h.overview_shown) && action != .Settings_Toggle && !toggle_ov_menu && !(h.overview_shown && !modal_now && action in OVERVIEW_SHORTCUTS) do continue
		if h.action_count >= len(h.actions) {
			fmt.eprintfln("term: gui: shortcut %v dropped: over %d waiting", action, len(h.actions))
			continue
		}
		h.actions[h.action_count] = action
		h.action_count += 1
	}
	for message in gui.errors_take(&h.ui) do fmt.eprintfln("term: %s", message)
}

// app_mark_chrome_dirty invalidates Term's gui layer so the next frame rebuilds it.
app_mark_chrome_dirty :: proc(app: ^Term_App) {
	if app != nil && app.gui.ready do gui.invalidate(&app.gui.ui)
}

// gui_host_encode draws the last frame into view, a layer of layer_size physical pixels with
// the window at its top left. False when nothing was drawn. Call it at most once per submit.
gui_host_encode :: proc(
	h: ^Gui_Host_State,
	encoder: contract.Gpu_CommandEncoder,
	view: contract.Gpu_TextureView,
	layer_size: [2]f32,
	splashes: []Water_Splash_3D,
	load_op: contract.Gpu_Load_Op,
) -> bool {
	if !h.ready do return false
	cmds := gui.commands(&h.ui)
	if len(cmds) == 0 && load_op != .Clear do return false

	err := cmd.gui_renderer_set_target(h.renderer, layer_size, h.density)
	if err == .None do err = _gui_water_upload(h, cmds, layer_size, splashes)
	host := cmd.Gui_Host {
		user          = h,
		resolve_image = gui_host_resolve_image,
		draw_custom   = _gui_draw_custom,
	}
	h.images_gone = 0
	draw_err := cmd.gui_renderer_encode(h.renderer, encoder, cmds, view, host, load_op)
	if h.images_gone > 0 {
		gui.invalidate(&h.ui) // the next frame names the pictures there are
		if h.renderer.stats.errors == h.images_gone do draw_err = .None
	}
	if err == .None do err = draw_err

	if err != h.draw_error {
		h.draw_error = err
		if err != .None do fmt.eprintfln("term: gui: drawing failed: %v, %v", err, h.renderer.stats)
	}
	return true
}

// gui_host_resolve_image lends the renderer the texture view of a tab's picture. A picture
// captured again since the frame was built may have a new view, which must not pass for the
// version the frame names, so it counts as gone.
gui_host_resolve_image :: proc(user: rawptr, image: gui.Image_Ref) -> contract.Gpu_TextureView {
	h := (^Gui_Host_State)(user)
	if image.key & ICON_KEY_BIT != 0 {
		view, ok := program_icon_resolve(&h.icons, image)
		if !ok {
			h.images_gone += 1
			return nil
		}
		return view
	}
	picture := snapshot.snapshot_get(h.snapshots, snapshot.Snapshot_Key(image.key))
	if picture == nil || overview_image_ref(picture).version != image.version {
		h.images_gone += 1
		return nil
	}
	return picture.view
}

@(private = "file")
_gui_water_init :: proc(h: ^Gui_Host_State) -> bool {
	config := WATER_CONFIG_DEFAULT
	config.pixels_per_meter *= f64(h.density)
	return water_pass_init(&h.water, h.device, h.queue, h.format, config, h.allocator)
}

// _gui_water_upload runs before the pass, where the clip of a command is not known yet: the
// water node sits at the root, so it has none.
@(private = "file")
_gui_water_upload :: proc(h: ^Gui_Host_State, cmds: []gui.Cmd, layer_size: [2]f32, splashes: []Water_Splash_3D) -> prim.Push_Error {
	for command in cmds {
		if command.kind != .Custom || command.custom != GUI_CUSTOM_WATER do continue
		r := command.rect
		return water_pass_upload(&h.water, {
			rect        = [4]f32{r.x, r.y, r.w, r.h} * h.density,
			clip        = prim.CLIP_NONE,
			screen_size = layer_size,
			opacity     = command.opacity,
		}, splashes)
	}
	return .None
}

@(private = "file")
_gui_draw_custom :: proc(user: rawptr, pass: contract.Gpu_RenderPassEncoder, draw: cmd.Custom_Draw) -> prim.Push_Error {
	h := (^Gui_Host_State)(user)
	if draw.custom != GUI_CUSTOM_WATER || draw.clip != prim.CLIP_NONE do return .Invalid_Args
	return .None if water_pass_draw(&h.water, pass) else .Backend_Unavailable
}

// ----------------------------------------------------------------------------
// Input
// ----------------------------------------------------------------------------

// gui_host_takes_keys reports whether keys and text belong to the gui.
gui_host_takes_keys :: proc(h: ^Gui_Host_State) -> bool {
	if !h.ready || gui_host_peek_in_front(h) do return false
	return h.overview_shown || gui.modal_active(&h.ui) || (h.ui.focus != 0 && !h.blurring)
}

// _over_gui reports whether pos is over the gui, and not over a peeked terminal in front of it.
@(private = "file")
_over_gui :: proc(h: ^Gui_Host_State, pos: [2]f32) -> bool {
	if gui_host_peek_in_front(h) && peek_input_contains(peek_geometry(h.layout, h.density), pos) do return false
	return gui.pointer_over_ui(&h.ui, pos)
}

// gui_host_on_focus_lost clears transient pointer/key latches when the OS window
// loses focus (e.g. while a native file dialog is open) so stale button or key
// state cannot interfere once focus returns.
gui_host_on_focus_lost :: proc(h: ^Gui_Host_State) {
	if h == nil || !h.ready do return
	if h.left_sent {
		gui.input_mouse_button(&h.ui, false)
		h.left_sent = false
	}
	h.buttons = {}
	h.blurring = false
	h.keys = {}
}

// gui_host_event feeds ev to the gui. True when the event is the gui's alone, so panes and
// legacy chrome must not see it. pane_holds_pointer: a drag that began there is going on.
gui_host_event :: proc(h: ^Gui_Host_State, ev: ^sdl3.Event, pane_holds_pointer: bool) -> (taken: bool) {
	if !h.ready do return false
	#partial switch ev.type {
	case .MOUSE_MOTION:
		pos := [2]f32{ev.motion.x, ev.motion.y}
		h.pointer_pos = pos
		return _gui_pointer_at(h, pos, pane_holds_pointer) || _pill_pointer_at(h, pos, pane_holds_pointer)

	case .MOUSE_BUTTON_DOWN:
		pos := [2]f32{ev.button.x, ev.button.y}
		h.pointer_pos = pos
		pill_over := _pill_pointer_at(h, pos, pane_holds_pointer)
		over := _gui_pointer_at(h, pos, pane_holds_pointer) || pill_over
		if over do h.buttons += {_button_index(ev.button.button)}
		if ev.button.button != sdl3.BUTTON_LEFT {
			if pill_over && ev.button.button == sdl3.BUTTON_RIGHT {
				h.pill_menu = true
				h.pill_menu_pos = pos
			} else if over && ev.button.button == sdl3.BUTTON_RIGHT {
				gui.input_mouse_move(&h.ui, pos.x, pos.y)
				gui.input_mouse_right_button(&h.ui, true)
			}
			return over
		}
		if pill_over {
			switch gui_pill_part_at(&h.pill, pos.x, pos.y) {
			case .Group: h.pill_action = .Tab_Overview_Toggle
			case .Title: h.pill_action = .Tab_List_Toggle
			case .None:  // pill padding and traffic-light clearance: no left action
			}
		}
		if !over {
			// The gui under a peeked terminal must not take the press for one on the sheet.
			if h.ui.focus == 0 || gui_host_peek_in_front(h) do return false
			// A press elsewhere ends the focus; the pane gets the press as well.
			gui.input_mouse_move(&h.ui, ev.button.x, ev.button.y)
			h.blurring = true
		}
		gui.input_mouse_button(&h.ui, true, ev.button.clicks)
		h.left_sent = true
		return over

	case .MOUSE_BUTTON_UP:
		index := _button_index(ev.button.button)
		taken = index in h.buttons
		if ev.button.button == sdl3.BUTTON_LEFT && h.left_sent {
			gui.input_mouse_move(&h.ui, ev.button.x, ev.button.y)
			gui.input_mouse_button(&h.ui, false, ev.button.clicks)
			h.left_sent = false
		}
		h.buttons -= {index}
		if taken {
			pos := [2]f32{ev.button.x, ev.button.y}
			_ = _gui_pointer_at(h, pos, pane_holds_pointer) || _pill_pointer_at(h, pos, pane_holds_pointer)
		}
		return taken

	case .MOUSE_WHEEL:
		if !_gui_pointer_at(h, {ev.wheel.mouse_x, ev.wheel.mouse_y}, pane_holds_pointer) do return false
		// SDL_events.h: x is "positive to the right", y "positive away from the user", which
		// is towards the start of the content.
		gui.input_scroll(&h.ui, ev.wheel.x * GUI_WHEEL_STEP, -ev.wheel.y * GUI_WHEEL_STEP)
		return true

	case .WINDOW_MOUSE_LEAVE:
		h.pointer_pos = {POINTER_AWAY, POINTER_AWAY}
		if h.pointer_inside && h.buttons == {} {
			gui.input_mouse_move(&h.ui, POINTER_AWAY, POINTER_AWAY)
			h.pointer_inside = false
		}
		return false

	case .KEY_DOWN:
		key := int(ev.key.scancode)
		known := key >= 0 && key < len(h.keys)
		no_mods := (ev.key.mod & (sdl3.KMOD_SHIFT | sdl3.KMOD_CTRL | sdl3.KMOD_ALT | sdl3.KMOD_GUI)) == sdl3.KMOD_NONE
		if h.top_bar_popover != .None && !ev.key.repeat && no_mods && ev.key.key == sdl3.K_ESCAPE { // gitleaks:allow (sdl3 key code)
			if h.top_bar_popover == .Background && h.top_bar_bg_sel.active {
				top_bar_bg_select_reset(&h.top_bar_bg_sel)
			} else {
				h.top_bar_popover = .None
				top_bar_bg_select_reset(&h.top_bar_bg_sel)
			}
			gui.invalidate(&h.ui)
			return true
		}
		// A key held since the gui had the keys does not start to type into a pane.
		if !gui_host_takes_keys(h) do return ev.key.repeat && known && h.keys[key]
		if known do h.keys[key] = true
		// Settings modal always closes on plain Esc even if a prior click on a
		// non-focusable row or native dialog transiently cleared ui.focus.
		higher_dialog := (h.quit != nil && modal_anim_shown(h.quit.dialog.anim)) || (h.takeover != nil && modal_anim_shown(h.takeover.anim))
		if h.settings != nil && h.settings.open && !higher_dialog && !ev.key.repeat && no_mods && ev.key.key == sdl3.K_ESCAPE { // gitleaks:allow (sdl3 key code)
			h.settings_res = {close = true}
			h.settings_has_res = true
			gui.invalidate(&h.ui)
			return true
		}
		_gui_key(h, ev.key)
		return true

	case .KEY_UP:
		key := int(ev.key.scancode)
		if key < 0 || key >= len(h.keys) || !h.keys[key] do return false
		h.keys[key] = false
		_gui_key(h, ev.key)
		return true

	case .TEXT_INPUT:
		if !gui_host_takes_keys(h) do return false
		gui.input_preedit(&h.ui, "", 0) // the composition ends with its text
		gui.input_text(&h.ui, string(ev.text.text))
		return true

	case .TEXT_EDITING:
		if !gui_host_takes_keys(h) do return false
		text := string(ev.edit.text)
		// SDL counts start in characters, gui in bytes; -1 is "not set".
		caret := utf8.rune_offset(text, int(ev.edit.start))
		gui.input_preedit(&h.ui, text, caret if caret >= 0 else len(text))
		return true
	}
	return false
}

// _gui_pointer_at moves the pointer and reports whether it is the gui's. The gui hears only
// of motion over it and of the pointer leaving it, so motion over a pane costs no frame.
@(private = "file")
_gui_pointer_at :: proc(h: ^Gui_Host_State, pos: [2]f32, pane_holds_pointer: bool) -> bool {
	inside := h.buttons != {} || (!pane_holds_pointer && _over_gui(h, pos))
	if (inside || h.pointer_inside) && gui.mouse_pos(&h.ui) != pos do gui.input_mouse_move(&h.ui, pos.x, pos.y)
	h.pointer_inside = inside
	return inside
}

@(private = "file")
_button_index :: proc "contextless" (button: u8) -> int {
	return int(button) & 31
}

@(private = "file")
_gui_key :: proc(h: ^Gui_Host_State, ev: sdl3.KeyboardEvent) {
	key := key_event_from_sdl(ev)
	gui.input_key(&h.ui, key.key, key.down, key.mods, key.repeat)
}

// gui_host_sync_text_input tells the input method where the caret is (either a
// focused gui text field, or the focused terminal pane's cursor). SDL text input
// itself is always on, because panes need it too.
gui_host_sync_text_input :: proc(h: ^Gui_Host_State, window: ^sdl3.Window) {
	if !h.ready do return
	rect, wanted := gui.text_input_wanted(&h.ui)
	if gui_host_peek_in_front(h) do rect, wanted = {}, false // the Overview's filter is below it
	if wanted {
		if wanted == h.text_active && rect == h.text_rect do return
		h.text_active = true
		h.text_rect = rect
		h.term_text_rect = {}
		if window == nil do return
		area := sdl3.Rect {
			x = c.int(rect.x),
			y = c.int(rect.y),
			w = max(c.int(rect.w), 1),
			h = max(c.int(rect.h), 1),
		}
		_ = sdl3.SetTextInputArea(window, &area, 0)
		return
	}

	ended := h.text_active
	if ended {
		h.text_active = false
		h.text_rect = {}
		gui.input_preedit(&h.ui, "", 0)
		if window != nil do _ = sdl3.ClearComposition(window)
	}
	if window == nil do return

	if cur, ok := terminal_cursor_logical_rect(h.layout, h.mux, h.density); ok {
		if ended || cur != h.term_text_rect {
			h.term_text_rect = cur
			area := sdl3.Rect {
				x = c.int(cur.x),
				y = c.int(cur.y),
				w = max(c.int(cur.w), 1),
				h = max(c.int(cur.h), 1),
			}
			_ = sdl3.SetTextInputArea(window, &area, 0)
		}
	} else if ended {
		h.term_text_rect = {}
		_ = sdl3.SetTextInputArea(window, nil, 0)
	}
}

@(private = "file")
_pill_pointer_at :: proc(h: ^Gui_Host_State, pos: [2]f32, pane_holds_pointer: bool) -> bool {
	// Top bar navigation (Pill 1, Pill 2, Popup Pill, Global Zone) is handled natively by
	// packages/gui both in normal view and while Overview is open.
	if h.pill_hover != .None {
		h.pill_hover = .None
		gui.invalidate(&h.ui)
	}
	return false
}

gui_host_cursor :: proc(h: ^Gui_Host_State) -> cursor.Mouse_Cursor {
	switch h.ui.cursor {
	case .Default:     return .Default
	case .Pointer:     return .Pointer
	case .Text:        return .Text
	case .Col_Resize:  return .Col_Resize
	case .Row_Resize:  return .Row_Resize
	case .Not_Allowed: return .Not_Allowed
	}
	return .Default
}

// ----------------------------------------------------------------------------
// Fonts and clipboard
// ----------------------------------------------------------------------------

// _gui_font is the face legacy chrome uses (Geist when it is installed with Term), else the
// system's UI font. The path is in path_buf or in temp memory.
@(private = "file")
_gui_font :: proc(path_buf: []u8) -> (font: sprite.Font_Source, ok: bool) {
	for candidate in plat_font.UI_FONT_DISCOVERY_PATHS {
		if path, found := plat_font.resolve_font_path(candidate); found do return {path = path}, true
	}
	match := tc.system_font_default(.Sans, path_buf) or_return
	return {path = match.path, face_index = match.face_index}, true
}

@(private = "file")
_gui_clipboard_get :: proc(_: rawptr, buf: []u8) -> (n: int, ok: bool) {
	text := plat_clip.clipboard_get_text() or_return
	if len(text) > len(buf) do return len(text), false // gui reports the size
	return copy(buf, text), true
}

@(private = "file")
_gui_clipboard_set :: proc(_: rawptr, text: string) -> bool {
	return plat_clip.clipboard_set_text(text)
}
