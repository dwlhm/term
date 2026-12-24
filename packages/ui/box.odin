package ui

// Pure RectCut layout primitives for two-pass immediate UI.

Ui_Box :: struct {
	rect:      [4]f32, // [x, y, w, h]
	id:        i16,
	parent_id: i16,
}

box_root :: proc "contextless" (w, h: f32) -> Ui_Box {
	return Ui_Box{rect = {0, 0, max(f32(0), w), max(f32(0), h)}}
}

box_from_rect :: proc "contextless" (r: [4]f32) -> Ui_Box {
	return Ui_Box{rect = {r[0], r[1], max(f32(0), r[2]), max(f32(0), r[3])}}
}

box_rect :: proc "contextless" (b: Ui_Box) -> [4]f32 {
	return b.rect
}

box_inset :: proc "contextless" (b: Ui_Box, pad_x, pad_y: f32) -> Ui_Box {
	return Ui_Box{
		rect      = {
			b.rect[0] + pad_x,
			b.rect[1] + pad_y,
			max(f32(0), b.rect[2] - 2.0 * pad_x),
			max(f32(0), b.rect[3] - 2.0 * pad_y),
		},
		id        = b.id,
		parent_id = b.parent_id,
	}
}

box_cut_left :: proc "contextless" (b: ^Ui_Box, w: f32, gap: f32 = 0) -> Ui_Box {
	if b == nil do return {}
	take := clamp(w, f32(0), b.rect[2])
	out := Ui_Box{
		rect      = {b.rect[0], b.rect[1], take, b.rect[3]},
		parent_id = b.id,
	}
	advance := min(b.rect[2], take + max(f32(0), gap))
	b.rect[0] += advance
	b.rect[2] -= advance
	return out
}

box_cut_right :: proc "contextless" (b: ^Ui_Box, w: f32, gap: f32 = 0) -> Ui_Box {
	if b == nil do return {}
	take := clamp(w, f32(0), b.rect[2])
	out := Ui_Box{
		rect      = {b.rect[0] + b.rect[2] - take, b.rect[1], take, b.rect[3]},
		parent_id = b.id,
	}
	advance := min(b.rect[2], take + max(f32(0), gap))
	b.rect[2] -= advance
	return out
}

box_cut_top :: proc "contextless" (b: ^Ui_Box, h: f32, gap: f32 = 0) -> Ui_Box {
	if b == nil do return {}
	take := clamp(h, f32(0), b.rect[3])
	out := Ui_Box{
		rect      = {b.rect[0], b.rect[1], b.rect[2], take},
		parent_id = b.id,
	}
	advance := min(b.rect[3], take + max(f32(0), gap))
	b.rect[1] += advance
	b.rect[3] -= advance
	return out
}

box_cut_bottom :: proc "contextless" (b: ^Ui_Box, h: f32, gap: f32 = 0) -> Ui_Box {
	if b == nil do return {}
	take := clamp(h, f32(0), b.rect[3])
	out := Ui_Box{
		rect      = {b.rect[0], b.rect[1] + b.rect[3] - take, b.rect[2], take},
		parent_id = b.id,
	}
	advance := min(b.rect[3], take + max(f32(0), gap))
	b.rect[3] -= advance
	return out
}

box_center_y :: proc "contextless" (b: Ui_Box, h: f32) -> Ui_Box {
	hh := clamp(h, f32(0), b.rect[3])
	y := b.rect[1] + (b.rect[3] - hh) * 0.5
	return Ui_Box{
		rect      = {b.rect[0], y, b.rect[2], hh},
		parent_id = b.id,
	}
}

box_center :: proc "contextless" (b: Ui_Box, w, h: f32) -> Ui_Box {
	ww := clamp(w, f32(0), b.rect[2])
	hh := clamp(h, f32(0), b.rect[3])
	x := b.rect[0] + (b.rect[2] - ww) * 0.5
	y := b.rect[1] + (b.rect[3] - hh) * 0.5
	return Ui_Box{
		rect      = {x, y, ww, hh},
		parent_id = b.id,
	}
}

box_contains :: proc "contextless" (parent, child: Ui_Box, eps: f32 = 0.5) -> bool {
	px0, py0, pw, ph := parent.rect[0], parent.rect[1], parent.rect[2], parent.rect[3]
	cx0, cy0, cw, ch := child.rect[0], child.rect[1], child.rect[2], child.rect[3]
	if pw < 0 || ph < 0 || cw < 0 || ch < 0 do return false
	return cx0 >= px0 - eps &&
		cy0 >= py0 - eps &&
		(cx0 + cw) <= (px0 + pw + eps) &&
		(cy0 + ch) <= (py0 + ph + eps)
}

// box_contains_point: (x, y) lies inside a non-empty box, edges included.
box_contains_point :: proc "contextless" (b: Ui_Box, x, y: f32) -> bool {
	r := b.rect
	return r[2] > 0 && r[3] > 0 && x >= r[0] && x <= r[0] + r[2] && y >= r[1] && y <= r[1] + r[3]
}

box_overlaps :: proc "contextless" (a, b: Ui_Box, eps: f32 = 0.5) -> bool {
	if a.rect[2] <= eps || a.rect[3] <= eps || b.rect[2] <= eps || b.rect[3] <= eps {
		return false
	}
	ax0, ay0 := a.rect[0], a.rect[1]
	ax1, ay1 := ax0 + a.rect[2], ay0 + a.rect[3]
	bx0, by0 := b.rect[0], b.rect[1]
	bx1, by1 := bx0 + b.rect[2], by0 + b.rect[3]
	return ax0 < bx1 - eps && ax1 > bx0 + eps && ay0 < by1 - eps && ay1 > by0 + eps
}
