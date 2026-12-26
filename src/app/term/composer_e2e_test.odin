package term

import "core:encoding/base64"
import "core:fmt"
import "core:testing"

import contract "../../../packages/composer/backend"
import layer "../../../packages/composer/layer"
import core_terminal "../../../packages/vt"
import extension "../../../packages/vt/extension"
import sess_feat "../../features/session"

_e2e_bytes: []u8
_e2e_w, _e2e_h: u32

_e2e_write_texture :: proc(queue: contract.Gpu_Queue, texture: contract.Gpu_Texture, data: []u8, width, height: u32) {
	_e2e_w, _e2e_h = width, height
	delete(_e2e_bytes)
	_e2e_bytes = make([]u8, len(data))
	copy(_e2e_bytes, data)
}

@test
test_bound_stream_pixels_reach_composer_layer_verbatim :: proc(t: ^testing.T) {
	h := _pixel_hooks_install()
	defer _pixel_hooks_restore(h)
	previous_write := contract.write_texture
	contract.write_texture = _e2e_write_texture
	defer {
		contract.write_texture = previous_write
		delete(_e2e_bytes)
		_e2e_bytes = nil
	}

	px := make([]u8, 4 * 4 * 4, context.temp_allocator)
	for &b, i in px do b = u8(i * 17 + 3)
	enc := base64.encode(px, allocator = context.temp_allocator)
	program := sess_feat.session_create({cols = 80, rows = 24}, 1, {})
	defer sess_feat.session_destroy(program)
	ks := core_terminal.terminal_kitty_state(&program.term)
	core_terminal.terminal_feed_string(&program.term, fmt.tprintf("\x1b_Ga=T,i=9,f=32,s=4,v=4,q=2;%s\x1b\\", enc))
	core_terminal.terminal_feed_string(&program.term, "\x1b]8400;2;5\x1b\\")
	core_terminal.terminal_feed_string(&program.term, "\x1b]8400;10;5;9\x1b\\")
	cs := core_terminal.terminal_surface_find(&program.term, 5)
	if !testing.expect(t, cs != nil && cs.image_id == 9, "program split and bound image 9") do return

	viewer := sess_feat.session_create({cols = 80, rows = 24}, 1, {})
	defer sess_feat.session_destroy(viewer)
	vs := core_terminal.terminal_surface_mirror(&viewer.term, core_terminal.terminal_surface_state(cs))
	if !testing.expect(t, vs != nil && vs.image_id == 9, "viewer mirrored the bound surface") do return
	source := extension.kitty_graphics_get_image(ks, 9)
	if !testing.expect(t, source != nil && len(source.pixels) == len(px), "parsed Kitty frame has every pixel") do return
	frames := [1]extension.Kitty_Frame{{width = 4, height = 4, pixels = source.pixels}}
	ok := extension.kitty_image_mirror(core_terminal.terminal_kitty_state(&viewer.term), extension.Kitty_Mirror_Image{
		id = 9, width = 4, height = 4, frames = frames[:],
	})
	if !testing.expect(t, ok, "viewer mirrored the streamed image") do return

	cv := new(Composer_View)
	defer layer.layer_pool_destroy(&cv.pipe.layer_pool)
	defer free(cv)
	_test_view(cv)
	wants := [1]App_Layer_Want{{key = {rawptr(viewer), 5}, rect = {0, 0, 4, 4}}}
	composer_view_sync_app_layers(cv, wants[:])
	testing.expect(t, wants[0].layer_id != 0 && !wants[0].fallback, "bound surface owns a composer layer")
	testing.expect_value(t, _e2e_w, u32(4))
	testing.expect_value(t, _e2e_h, u32(4))
	testing.expect(t, len(_e2e_bytes) == len(px) && string(_e2e_bytes) == string(px), "layer upload is byte-for-byte the program frame")
}
