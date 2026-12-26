package term

// Multi-Surface (OSC 8400) Floating Pane Geometry & Modal Chrome.
// Part of Tier 3 Application Shell (src/app/term/*).

import gui_widgets "../../../packages/gui/widgets"
import core_terminal "../../../packages/vt"
import mux_feat "../../features/multiplexer"

// surface_popup_body_rect computes the floating Pane_Entry rectangle (including
// standard `pane_pad_x` and `pane_pad_y`) for a `.Popup` surface.
surface_popup_body_rect :: proc(
	content_area: [4]f32,
	root_rect: [4]f32,
	t: ^core_terminal.Terminal,
	s: ^core_terminal.Terminal_Surface,
	metrics: Visual_Metrics,
) -> [4]f32 {
	if t == nil || s == nil do return {}
	cw := max(1.0, metrics.cell_w)
	ch := max(1.0, metrics.cell_h)
	scale := max(1.0, metrics.scale)
	hdr_h := (32.0 * scale) if (s.chrome != .None && s.title_len > 0) else 0.0
	bw := f32(max(1, s.req_w)) * cw + 2.0 * metrics.pane_pad_x
	bh := f32(max(1, s.req_h)) * ch + 2.0 * metrics.pane_pad_y
	bx := content_area[0]
	by := content_area[1]
	switch s.anchor {
	case .Center:
		bx = content_area[0] + (content_area[2] - bw) * 0.5
		by = content_area[1] + (content_area[3] - (bh + hdr_h)) * 0.5 + hdr_h
	case .Absolute:
		bx = content_area[0] + f32(max(0, s.req_x - 1)) * cw
		by = content_area[1] + f32(max(0, s.req_y - 1)) * ch + hdr_h
	case .Cursor:
		bx = root_rect[0] + f32(t.parser.cursor.col + s.req_x) * cw
		by = root_rect[1] + metrics.pane_pad_y + f32(t.parser.cursor.row + 1 + s.req_y) * ch + hdr_h
		if by + bh > content_area[1] + content_area[3] {
			above := root_rect[1] + metrics.pane_pad_y + f32(t.parser.cursor.row) * ch - bh
			if above >= content_area[1] + hdr_h do by = above
		}
	}
	min_x := content_area[0] + 4.0 * scale
	min_y := content_area[1] + hdr_h + 4.0 * scale
	max_x := max(min_x, content_area[0] + content_area[2] - bw - 4.0 * scale)
	max_y := max(min_y, content_area[1] + content_area[3] - bh - 4.0 * scale)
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
	title := core_terminal.terminal_surface_title(s) if s.title_len > 0 else ""
	return gui_widgets.Panel_Props{
		content_rect = {pane.rect[0] * inv, pane.rect[1] * inv, pane.rect[2] * inv, pane.rect[3] * inv},
		title        = title,
		modal        = s.chrome == .Modal,
		opacity      = 1.0,
	}, true
}
