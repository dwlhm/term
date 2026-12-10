package terminal_kitty

import contract "../../contract"
import core_terminal "../../../../../packages/vt"
import ext "../../../../../packages/vt/extension"

Kitty_Draw_Batch :: struct {
	gpu_group:      rawptr,
	start_instance: int,
	instance_count: int,
	z_index:        int,
}

_kitty_calc_placement_record :: proc(
	p: ^ext.Kitty_Placement,
	img: ^ext.Kitty_Image,
	pane_rect: [4]f32,
	cell_w, cell_h, pad_x, pad_y: f32,
	scroll_offset: int,
) -> contract.Instance_Record {
	u0: f32 = 0.0
	v0: f32 = 0.0
	u1: f32 = 1.0
	v1: f32 = 1.0

	if p.src_w > 0 && p.src_h > 0 && img.width > 0 && img.height > 0 {
		u0 = f32(p.src_x) / f32(img.width)
		v0 = f32(p.src_y) / f32(img.height)
		u1 = f32(p.src_x + p.src_w) / f32(img.width)
		v1 = f32(p.src_y + p.src_h) / f32(img.height)
	}

	qx := pane_rect[0] + pad_x + f32(p.x_col) * cell_w + f32(p.cell_x_offset)
	qy := pane_rect[1] + pad_y + f32(p.y_row + scroll_offset) * cell_h + f32(p.cell_y_offset)
	qw := f32(p.cols) * cell_w
	qh := f32(p.rows) * cell_h

	return contract.Instance_Record{
		pos_size = {qx, qy, qw, qh},
		uv_rect  = {u0, v0, u1, v1},
		fg_color = {1, 1, 1, 1},
		bg_color = {0, 0, 0, 0},
	}
}

_kitty_fallback_image :: proc(term: ^core_terminal.Terminal, id: u16) -> ^ext.Kitty_Image {
	s := core_terminal.terminal_surface_find(term, id)
	if s == nil || s.image_id == 0 do return nil
	for i in 0 ..< term.extensions.ext_count {
		e := &term.extensions.extensions[i]
		if e.name != "kitty_graphics" || e.user_data == nil do continue
		kstate := (^ext.Kitty_Extension)(e.user_data)
		img := ext.kitty_graphics_get_image(kstate, s.image_id)
		if img != nil && img.is_active do return img
	}
	return nil
}

_kitty_has_fallback :: proc(term: ^core_terminal.Terminal) -> bool {
	for id in 0 ..< core_terminal.MAX_SURFACES {
		if !term.fallback_surface_ids[id] do continue
		img := _kitty_fallback_image(term, u16(id))
		if img != nil && img.gpu_group != nil do return true
	}
	return false
}

// _kitty_emit_fallbacks draws layer-starved surfaces as regular Kitty quads,
// using the fit rect the app computed for its composer layer path.
_kitty_emit_fallbacks :: proc(r: ^Kitty_Renderer, term: ^core_terminal.Terminal) {
	for id in 0 ..< core_terminal.MAX_SURFACES {
		if !term.fallback_surface_ids[id] do continue
		s := core_terminal.terminal_surface_find(term, u16(id))
		img := _kitty_fallback_image(term, u16(id))
		if s == nil || img == nil || img.gpu_group == nil do continue
		if s.fallback_dest[2] <= 0 || s.fallback_dest[3] <= 0 || s.fallback_src[2] <= 0 || s.fallback_src[3] <= 0 do continue
		u0 := s.fallback_src[0] / f32(img.width)
		v0 := s.fallback_src[1] / f32(img.height)
		u1 := (s.fallback_src[0] + s.fallback_src[2]) / f32(img.width)
		v1 := (s.fallback_src[1] + s.fallback_src[3]) / f32(img.height)
		start := len(r.instance_data)
		append(&r.instance_data, contract.Instance_Record{
			pos_size = s.fallback_dest,
			uv_rect  = {u0, v0, u1, v1},
			fg_color = {1, 1, 1, 1},
		})
		append(&r.draw_batches, Kitty_Draw_Batch{
			gpu_group      = img.gpu_group,
			start_instance = start,
			instance_count = 1,
			z_index        = 0,
		})
	}
}
