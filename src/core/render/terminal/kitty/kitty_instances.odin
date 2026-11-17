package terminal_kitty

import contract "../../contract"
import ext "../../../terminal/extension"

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

	qx := pane_rect[0] + pad_x + f32(p.x_col) * cell_w
	qy := pane_rect[1] + pad_y + f32(p.y_row + scroll_offset) * cell_h
	qw := f32(p.cols) * cell_w
	qh := f32(p.rows) * cell_h

	return contract.Instance_Record{
		pos_size = {qx, qy, qw, qh},
		uv_rect  = {u0, v0, u1, v1},
		fg_color = {1, 1, 1, 1},
		bg_color = {0, 0, 0, 0},
	}
}
