package terminal_tests

import "core:encoding/base64"
import "core:fmt"
import "core:strings"
import "core:testing"
import term "../"
import ext "../extension"

@(private = "file")
_feed_dummy_image :: proc(t: ^term.Terminal, id: u32, w, h: int) {
	px := make([]u8, w * h * 4, context.temp_allocator)
	for i in 0 ..< len(px) do px[i] = u8((i * 17) & 0xff)
	enc := base64.encode(px, base64.ENC_TABLE, context.temp_allocator)
	term.terminal_feed_string(t, fmt.tprintf("\x1b_Ga=t,q=2,i=%d,f=32,s=%d,v=%d;%s\x1b\\", id, w, h, enc))
}

@(test)
test_paint_surface_binding_restored :: proc(t: ^testing.T) {
	src, dst: term.Terminal
	term.terminal_init(&src, 10, 40)
	term.terminal_init(&dst, 10, 40)
	defer term.terminal_destroy(&src)
	defer term.terminal_destroy(&dst)
	term.terminal_register_extension(&src, ext.kitty_graphics_extension_make())
	term.terminal_register_extension(&dst, ext.kitty_graphics_extension_make())

	term.terminal_feed_string(&src, "\x1b]8400;3;5;20;6;0;0;0;10;1;0\x1b\\")
	term.terminal_feed_string(&src, "\x1b]8400;10;5;7;1\x1b\\")
	_feed_dummy_image(&src, 7, 2, 2)

	out: [dynamic]u8
	defer delete(out)
	term.terminal_paint(&src, &out, 0)
	term.terminal_feed_bytes(&dst, out[:])

	surf := term.terminal_surface_find(&dst, 5)
	testing.expect(t, surf != nil, "surface 5 restored")
	if surf != nil {
		testing.expect_value(t, surf.image_id, u32(7))
		testing.expect_value(t, surf.fit, ext.Surface_Fit.Cover)
	}

	ks := term.terminal_kitty_state(&dst)
	testing.expect(t, ext.kitty_is_pinned(ks, 7), "pin restored on dst")
	img := ext.kitty_graphics_get_image(ks, 7)
	testing.expect(t, img != nil, "small pinned image re-transmitted")
	if img != nil {
		src_ks := term.terminal_kitty_state(&src)
		src_img := ext.kitty_graphics_get_image(src_ks, 7)
		testing.expect_value(t, string(img.pixels), string(src_img.pixels))
	}
}

@(test)
test_paint_canvas_skip_bytes_omits_large_pinned_image :: proc(t: ^testing.T) {
	src, dst: term.Terminal
	term.terminal_init(&src, 10, 40)
	term.terminal_init(&dst, 10, 40)
	defer term.terminal_destroy(&src)
	defer term.terminal_destroy(&dst)
	term.terminal_register_extension(&src, ext.kitty_graphics_extension_make())
	term.terminal_register_extension(&dst, ext.kitty_graphics_extension_make())

	term.terminal_feed_string(&src, "\x1b]8400;3;5;20;6;0;0;0;10;1;0\x1b\\")
	term.terminal_feed_string(&src, "\x1b]8400;10;5;99;2\x1b\\")

	// Pinned image > 4 MiB: 1200 x 1200 x 4 = 5_760_000 bytes
	W, H := 1200, 1200
	size := W * H * 4
	ks := term.terminal_kitty_state(&src)
	ks.images[0] = {
		id = 99,
		width = W,
		height = H,
		pixels = make([]u8, size, ks.allocator),
		is_active = true,
	}

	out: [dynamic]u8
	defer delete(out)
	term.terminal_paint(&src, &out, 0)

	// Output length must be < 1 MiB because 5.7 MB image was skipped
	testing.expect(t, len(out) < 1_048_576, fmt.tprintf("out len %d must be < 1 MiB", len(out)))
	testing.expect(t, !strings.contains(string(out[:]), "i=99"), "image 99 payload not transmitted")

	// Feed to fresh terminal: EC-4 no crash, surface remains bound
	term.terminal_feed_bytes(&dst, out[:])
	surf := term.terminal_surface_find(&dst, 5)
	testing.expect(t, surf != nil, "surface 5 restored")
	if surf != nil {
		testing.expect_value(t, surf.image_id, u32(99))
		testing.expect_value(t, surf.fit, ext.Surface_Fit.Stretch)
	}
	dst_ks := term.terminal_kitty_state(&dst)
	testing.expect(t, ext.kitty_is_pinned(dst_ks, 99), "id 99 pinned in dst")
	testing.expect(t, ext.kitty_graphics_get_image(dst_ks, 99) == nil, "image 99 not in store yet")
}
