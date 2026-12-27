package term

// Multi-Surface (OSC 8400) Floating Pane Geometry & Modal Chrome.
// Part of Tier 3 Application Shell (src/app/term/*).

import gui_widgets "../../../packages/gui/widgets"
import core_terminal "../../../packages/vt"
import mux_feat "../../features/multiplexer"

// The smallest popup a user can make by resizing, in logical pixels.
POPUP_MIN_SIZE :: [2]f32{220, 120}

// Between a popup, with its pill, and the edges of the content area, in logical pixels.
POPUP_MARGIN :: f32(4)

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
	margin := POPUP_MARGIN * scale
	if size, by_user := sized.?; by_user {
		least := POPUP_MIN_SIZE * scale
		bw = clamp(size.x * scale, least.x, max(least.x, content_area[2] - 2.0 * margin))
		bh = clamp(size.y * scale, least.y, max(least.y, content_area[3] - pill_h - 2.0 * margin))
	}
	bx := content_area[0]
	by := content_area[1]
	switch s.anchor {
	case .Center:
		bx = content_area[0] + (content_area[2] - bw) * 0.5
		by = content_area[1] + (content_area[3] - (bh + pill_h)) * 0.5 + pill_h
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
	if pos, by_user := placed.?; by_user {
		bx = content_area[0] + pos.x * scale
		by = content_area[1] + pos.y * scale
	}
	min_x := content_area[0] + margin
	min_y := content_area[1] + pill_h + margin
	max_x := max(min_x, content_area[0] + content_area[2] - bw - margin)
	max_y := max(min_y, content_area[1] + content_area[3] - bh - margin)
	return {clamp(bx, min_x, max_x), clamp(by, min_y, max_y), bw, bh}
}

surface_view_chrome_props :: proc(
	pane: ^mux_feat.Pane_Entry,
	density: f32,
) -> (props: gui_widgets.Panel_Props, ok: bool) {
	if pane == nil || !pane.is_floating || pane.session == nil do return {}, false
	s := core_terminal.terminal_surface_find(&pane.session.term, pane.surface_id)
	if s == nil || !s.visible || s.chrome == .None do return {}, false
	inv := 1.0 / max(f32(1.0), density)
	props = {
		content_rect = {pane.rect[0] * inv, pane.rect[1] * inv, pane.rect[2] * inv, pane.rect[3] * inv},
		modal        = s.chrome == .Modal,
		opacity      = 1.0,
		no_resize    = !s.resizable,
		title       = core_terminal.terminal_surface_title(s),
	}
	popup_panel_status(&props, pane.session)
	return props, true
}
