package term

import "core:testing"

@(test)
test_pane_content_pixel_size_standard :: proc(t: ^testing.T) {
	rect := [4]f32{10, 20, 800, 600}
	pad_x: f32 = 8
	pad_y: f32 = 8
	backing: f32 = 2.0

	w_px, h_px, sp := pane_content_pixel_size(rect, pad_x, pad_y, backing)
	// bw = 800 - 16 = 784, bh = 600 - 16 = 584, scale_pct = 200
	testing.expect_value(t, w_px, u32(784))
	testing.expect_value(t, h_px, u32(584))
	testing.expect_value(t, sp, u16(200))
}

@(test)
test_pane_content_pixel_size_1x :: proc(t: ^testing.T) {
	rect := [4]f32{0, 0, 400, 300}
	pad_x: f32 = 4
	pad_y: f32 = 4
	backing: f32 = 1.0

	w_px, h_px, sp := pane_content_pixel_size(rect, pad_x, pad_y, backing)
	testing.expect_value(t, w_px, u32(392))
	testing.expect_value(t, h_px, u32(292))
	testing.expect_value(t, sp, u16(100))
}
