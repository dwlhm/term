package term

// Multi-Surface (OSC 8400) Floating Pane Geometry & Modal Chrome.
// Part of Tier 3 Application Shell (src/app/term/*).

import "core:os"
import "core:time"
import gui "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import core_terminal "../../../packages/vt"
import terminal_render "../../core/render/terminal"
import hl "../../../packages/headless"
import mux_feat "../../features/multiplexer"
import rt "../../features/session_runtime"

// The smallest popup a user can make by resizing, in logical pixels.
POPUP_MIN_SIZE :: [2]f32{220, 120}

// Between a popup, with its pill, and the edges of the content area, in logical pixels.
POPUP_MARGIN :: f32(4)

// How much of the content area's width and height a new popup session takes.
POPUP_SESSION_SHARE :: f32(0.72)

// Opacity of floating popups when focus is on a tiled (non-floating) pane.
POPUP_UNFOCUSED_OPACITY :: f32(0.50)

@(private = "file")
POPUP_OPACITY_OMEGA :: f32(28.0) // critically damped (~150ms settle)
@(private = "file")
POPUP_OPACITY_EPS :: f32(0.002)
@(private = "file")
POPUP_OPACITY_VEL_EPS :: f32(0.01)
@(private = "file")
POPUP_OPACITY_FRAME :: 16 * time.Millisecond

Popup_Opacity_Anim :: struct {
	opacity:  f32,
	vel:      f32,
	has_init: bool,
	last_ns:  time.Duration,
	has_time: bool,
}

// popup_target_opacity returns 1.0 when Peek is active, no floating popup is visible,
// or focus is on any floating popup; otherwise POPUP_UNFOCUSED_OPACITY so the tiled
// terminal behind stays legible.
popup_target_opacity :: proc(mux: ^mux_feat.Multiplexer, peek_active: bool) -> f32 {
	if peek_active || mux == nil do return 1.0
	has_visible_popup := false
	for &pane in mux.panes {
		if pane.is_floating && !pane.is_minimized && pane.rect[2] > 0 && pane.rect[3] > 0 {
			has_visible_popup = true
			break
		}
	}
	if !has_visible_popup do return 1.0
	focused := mux_feat.multiplexer_get_focused_pane(mux)
	if focused != nil && focused.is_floating do return 1.0
	return POPUP_UNFOCUSED_OPACITY
}

// popup_opacity_step advances the critically-damped opacity spring toward target
// and schedules gui.request_wake while in motion.
popup_opacity_step :: proc(a: ^Popup_Opacity_Anim, ui: ^gui.Ui, now: time.Duration, target: f32) -> f32 {
	clamped_target := clamp(target, f32(0.0), f32(1.0))
	if a == nil do return clamped_target
	if !a.has_init {
		a.opacity = clamped_target
		a.vel = 0
		a.has_init = true
		a.last_ns = now
		a.has_time = false
		return clamped_target
	}
	if abs(clamped_target - a.opacity) <= POPUP_OPACITY_EPS && abs(a.vel) <= POPUP_OPACITY_VEL_EPS {
		a.opacity = clamped_target
		a.vel = 0
		a.has_time = false
		return clamped_target
	}
	dt: f32 = 0
	if a.has_time && now > a.last_ns {
		dt = clamp(f32(time.duration_seconds(now - a.last_ns)), f32(0.0), f32(0.05))
	}
	a.last_ns = now
	a.has_time = true
	if dt > 0 {
		a.opacity, a.vel = gui.spring_step(a.opacity, a.vel, clamped_target, POPUP_OPACITY_OMEGA, 1.0, dt)
	}
	if abs(clamped_target - a.opacity) <= POPUP_OPACITY_EPS && abs(a.vel) <= POPUP_OPACITY_VEL_EPS {
		a.opacity = clamped_target
		a.vel = 0
		a.has_time = false
	} else if ui != nil {
		gui.request_wake(ui, now + POPUP_OPACITY_FRAME)
	}
	return clamp(a.opacity, f32(0.0), f32(1.0))
}

// surface_popup_body_rect computes the floating Pane_Entry rectangle (including
// standard `pane_pad_x` and `pane_pad_y`) for a `.Popup` surface. placed is where the user
// dragged it (Pane_Entry.placed); without it the surface's anchor decides. sized is the size
// the user gave it (Pane_Entry.sized), kept between POPUP_MIN_SIZE and content_area; without it
// the program's cells decide. Either way the popup and its action pill stay inside
// content_area, as far as they fit.
surface_popup_body_rect :: proc(
	content_area: [4]f32,
	root_rect: [4]f32,
	t: ^core_terminal.Terminal,
	s: ^core_terminal.Terminal_Surface,
	metrics: Visual_Metrics,
	placed: Maybe([2]f32) = nil,
	sized: Maybe([2]f32) = nil,
) -> [4]f32 {
	if t == nil || s == nil do return {}
	cw := max(1.0, metrics.cell_w)
	ch := max(1.0, metrics.cell_h)
	scale := max(1.0, metrics.scale)
	pill_h := gui_widgets.PANEL_PILL_RISE * scale if s.chrome != .None else 0.0
	bw := f32(max(1, s.req_w)) * cw + 2.0 * metrics.pane_pad_x
	bh := f32(max(1, s.req_h)) * ch + 2.0 * metrics.pane_pad_y
	if size, by_user := sized.?; by_user {
		body := _popup_fit_size(content_area, size * scale, pill_h, scale)
		bw, bh = body.x, body.y
	}
	bx := content_area[0]
	by := content_area[1]
	switch s.anchor {
	case .Center:
		at := _popup_centered(content_area, {bw, bh}, pill_h)
		bx, by = at.x, at.y
	case .Absolute:
		bx = content_area[0] + f32(max(0, s.req_x - 1)) * cw
		by = content_area[1] + f32(max(0, s.req_y - 1)) * ch + pill_h
	case .Cursor:
		bx = root_rect[0] + f32(t.parser.cursor.col + s.req_x) * cw
		by = root_rect[1] + metrics.pane_pad_y + f32(t.parser.cursor.row + 1 + s.req_y) * ch + pill_h
		if by + bh > content_area[1] + content_area[3] {
			above := root_rect[1] + metrics.pane_pad_y + f32(t.parser.cursor.row) * ch - bh
			if above >= content_area[1] + pill_h do by = above
		}
	}
	return _popup_fit_place(content_area, {bx, by}, {bw, bh}, pill_h, scale, placed)
}

// popup_session_rect is the pane of a popup that shows a session of its own. Without a size or a
// place from the user it is centered and takes POPUP_SESSION_SHARE of content_area.
popup_session_rect :: proc(
	content_area: [4]f32,
	metrics: Visual_Metrics,
	placed: Maybe([2]f32) = nil,
	sized: Maybe([2]f32) = nil,
) -> [4]f32 {
	scale := max(1.0, metrics.scale)
	pill_h := gui_widgets.PANEL_PILL_RISE * scale
	want := content_area.zw * POPUP_SESSION_SHARE
	if size, by_user := sized.?; by_user do want = size * scale
	size := _popup_fit_size(content_area, want, pill_h, scale)
	return _popup_fit_place(content_area, _popup_centered(content_area, size, pill_h), size, pill_h, scale, placed)
}

@(private = "file")
_popup_centered :: proc(area: [4]f32, size: [2]f32, pill_h: f32) -> [2]f32 {
	return {
		area[0] + (area[2] - size.x) * 0.5,
		area[1] + (area[3] - (size.y + pill_h)) * 0.5 + pill_h,
	}
}

// _popup_fit_size keeps size, in pixels, between POPUP_MIN_SIZE and what fits in area.
@(private = "file")
_popup_fit_size :: proc(area: [4]f32, size: [2]f32, pill_h, scale: f32) -> [2]f32 {
	least := POPUP_MIN_SIZE * scale
	margin := POPUP_MARGIN * scale
	return {
		clamp(size.x, least.x, max(least.x, area[2] - 2.0 * margin)),
		clamp(size.y, least.y, max(least.y, area[3] - pill_h - 2.0 * margin)),
	}
}

// _popup_fit_place puts a popup where the user dragged it, else at at, and keeps it in area.
@(private = "file")
_popup_fit_place :: proc(area: [4]f32, at, size: [2]f32, pill_h, scale: f32, placed: Maybe([2]f32)) -> [4]f32 {
	at := at
	if pos, by_user := placed.?; by_user do at = area.xy + pos * scale
	margin := POPUP_MARGIN * scale
	min_x := area[0] + margin
	min_y := area[1] + pill_h + margin
	max_x := max(min_x, area[0] + area[2] - size.x - margin)
	max_y := max(min_y, area[1] + area[3] - size.y - margin)
	return {clamp(at.x, min_x, max_x), clamp(at.y, min_y, max_y), size.x, size.y}
}

// surface_view_chrome_props is the frame the gui draws around a popup; false for a pane without
// one, a peek's included: that has a sheet of its own.
surface_view_chrome_props :: proc(
	pane: ^mux_feat.Pane_Entry,
	density: f32,
	opacity: f32 = 1.0,
) -> (props: gui_widgets.Panel_Props, ok: bool) {
	if pane == nil || !pane.is_floating || pane.session == nil do return {}, false
	if mux_feat.pane_is_popup_session(pane) {
		title := mux_feat.pane_popup_title(pane)
		// When the popup has the default "Shell" title, show the live foreground
		// process or working directory so programs like vim reflect in the header.
		if title == "" || title == "Shell" {
			scratch: [256]u8
			raw := hl.session_resolve_title(pane.session, scratch[:], os.get_env(rt.HOME_ENV, context.temp_allocator), "Shell")
			if len(raw) > 0 do title = tab_title_mask_path(raw, context.temp_allocator)
		}
		props.title = title
	} else {
		s := core_terminal.terminal_surface_find(&pane.session.term, pane.surface_id)
		if s == nil || !s.visible || s.chrome == .None do return {}, false
		props.modal = s.chrome == .Modal
		props.no_resize = !s.resizable
		props.title = core_terminal.terminal_surface_title(s)
	}
	inv := 1.0 / max(f32(1.0), density)
	props.content_rect = {pane.rect[0] * inv, pane.rect[1] * inv, pane.rect[2] * inv, pane.rect[3] * inv}
	props.opacity = clamp(opacity, f32(0.0), f32(1.0))
	props.theme = term_panel_theme(term_palette())
	// The card is the background of the popup's cells: OSC 11's, or the foreground under DECSCNM.
	if _, program_bg := terminal_render.terminal_default_colors(&pane.session.term); program_bg != nil {
		c := program_bg.?
		props.theme.bg = gui.rgba(u8(c.r * 255 + 0.5), u8(c.g * 255 + 0.5), u8(c.b * 255 + 0.5))
	}
	popup_panel_status(&props, pane.session)
	return props, true
}
