package term

// pane_content_pixel_size: the real backing-pixel size of a pane's content box
// (rect minus padding; layout rects are already in backing pixels) and the
// window's backing scale as a percentage (200 = Retina). Unknown scale → 100.
pane_content_pixel_size :: proc(rect: [4]f32, pad_x, pad_y, backing_scale: f32) -> (w_px, h_px: u32, scale_pct: u16) {
	w_px = u32(max(0.0, rect[2] - 2.0 * pad_x) + 0.5)
	h_px = u32(max(0.0, rect[3] - 2.0 * pad_y) + 0.5)
	scale_pct = u16((backing_scale if backing_scale > 0.0 else 1.0) * 100.0 + 0.5)
	return
}
