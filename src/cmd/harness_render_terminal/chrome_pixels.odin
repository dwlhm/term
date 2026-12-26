package main

// Pixel check of packages/composer/cmd on the real GPU: commands land in list
// order whatever their kind, and nothing is drawn outside a command's clip_rect.

import "core:fmt"
import "vendor:wgpu"

import chrome_render "../../../packages/composer/cmd"
import draw_list "../../../packages/ui/draw_list"
import contract "../../../packages/composer/backend"

CHROME_TEST_W :: 256 // a 1024-byte row: a multiple of 256, as buffer copies need
CHROME_TEST_H :: 128
CHROME_TEST_TOLERANCE :: 2

_CHROME_RED   :: [4]f32{1, 0, 0, 1}
_CHROME_GREEN :: [4]f32{0, 1, 0, 1}
_CHROME_BLUE  :: [4]f32{0, 0, 1, 1}

_Chrome_Probe :: struct {
	name: string,
	x, y: int,
	want: [4]u8, // r, g, b, a
}

// No atlas is set, so every glyph is a solid block of the run's colour: 19 px wide at a height of 43.
_chrome_test_list :: proc(dl: ^draw_list.Ui_Draw_List) {
	// A shape over text hides it; text over that shape shows.
	draw_list.ui_draw_text(dl, {10, 10, 19, 43}, "A", _CHROME_RED)
	draw_list.ui_draw_rounded_rect(dl, {4, 4, 40, 30}, _CHROME_BLUE, 0)
	draw_list.ui_draw_text(dl, {10, 4, 9, 20}, "A", _CHROME_GREEN)

	// Only x 60..70 of each of these may show.
	draw_list.ui_draw_rect(dl, {50, 10, 40, 20}, _CHROME_RED, {60, 0, 70, 128})
	draw_list.ui_draw_text(dl, {55, 40, 19, 43}, "A", _CHROME_GREEN, {60, 0, 70, 128})
	// The clip ends with its command.
	draw_list.ui_draw_rect(dl, {50, 100, 40, 20}, _CHROME_BLUE)
	// A clip that leaves nothing, and one that reaches past the target.
	draw_list.ui_draw_rect(dl, {100, 10, 20, 20}, _CHROME_RED, {110, 10, 110, 30})
	draw_list.ui_draw_rect(dl, {100, 40, 20, 20}, _CHROME_RED, {-50, -50, 9000, 9000})
	draw_list.ui_draw_rect(dl, {100, 70, 20, 20}, _CHROME_RED, {300, 0, 400, 128})

	quarters := draw_list.Ui_Image{key = _CHROME_QUARTERS}
	draw_list.ui_draw_image(dl, {130, 0, 40, 40}, quarters)
	draw_list.ui_draw_image(dl, {180, 0, 40, 40}, quarters, uv = {0.5, 0, 1, 0.5})
	draw_list.ui_draw_image(dl, {130, 50, 40, 40}, quarters, radius = 20)
	draw_list.ui_draw_image(dl, {180, 50, 40, 40}, quarters, clip_rect = {180, 50, 200, 90})
	draw_list.ui_draw_image(dl, {230, 50, 20, 20}, quarters, uv = {0, 0, 0.25, 0.25}, color = {1, 1, 1, 0.5})
	draw_list.ui_draw_image(dl, {230, 0, 20, 20}, {key = _CHROME_YELLOW + 1})
	draw_list.ui_draw_image(dl, {160, 95, 20, 20}, {key = _CHROME_YELLOW})
	draw_list.ui_draw_rect(dl, {160, 95, 10, 20}, _CHROME_BLUE)
}

// The pictures: quarters is red, green / blue, white at half alpha; yellow is all yellow.
_CHROME_QUARTERS :: 1
_CHROME_YELLOW   :: 2
_CHROME_PICTURE_SIZE :: 8

_Chrome_Pictures :: struct {
	textures: [2]contract.Gpu_Texture,
	views:    [2]contract.Gpu_TextureView,
}

_chrome_picture_view :: proc(ctx: rawptr, key: u64) -> contract.Gpu_TextureView {
	pics := (^_Chrome_Pictures)(ctx)
	if key < 1 || key > len(pics.views) do return nil
	return pics.views[key - 1]
}

_chrome_pictures_init :: proc(h: ^Harness_State, pics: ^_Chrome_Pictures) -> bool {
	S :: _CHROME_PICTURE_SIZE
	for i in 0 ..< len(pics.textures) {
		pixels: [S * S][4]u8
		for &px, at in pixels {
			right, bottom := at % S >= S / 2, at / S >= S / 2
			switch {
			case i == _CHROME_YELLOW - 1: px = {255, 255, 0, 255}
			case right && bottom:         px = {128, 128, 128, 128}
			case right:                   px = {0, 255, 0, 255}
			case bottom:                  px = {0, 0, 255, 255}
			case:                         px = {255, 0, 0, 255}
			}
			if h.format == .BGRA8_Unorm do px = px.bgra
		}
		pics.textures[i] = contract.create_texture(h.device, S, S, h.format, contract.Gpu_Texture_Usage.Copy_Dst | contract.Gpu_Texture_Usage.Texture_Binding)
		if rawptr(pics.textures[i]) == nil do return false
		contract.write_texture(h.queue, pics.textures[i], ([^]u8)(&pixels)[:size_of(pixels)], S, S)
		pics.views[i] = contract.create_texture_view(pics.textures[i])
		if rawptr(pics.views[i]) == nil do return false
	}
	return true
}

_chrome_pictures_destroy :: proc(pics: ^_Chrome_Pictures) {
	for view in pics.views do if rawptr(view) != nil do contract.destroy_texture_view(view)
	for tex in pics.textures do if rawptr(tex) != nil do contract.destroy_texture(tex)
}

_CHROME_PROBES := [?]_Chrome_Probe{
	{"text under a shape is hidden", 25, 25, {0, 0, 255, 255}},
	{"text past the shape still shows", 15, 45, {255, 0, 0, 255}},
	{"text over the shape shows", 13, 12, {0, 255, 0, 255}},
	{"shape left of its clip", 55, 15, {0, 0, 0, 0}},
	{"shape inside its clip", 65, 15, {255, 0, 0, 255}},
	{"shape right of its clip", 75, 15, {0, 0, 0, 0}},
	{"text left of its clip", 57, 60, {0, 0, 0, 0}},
	{"text inside its clip", 65, 60, {0, 255, 0, 255}},
	{"text right of its clip", 72, 60, {0, 0, 0, 0}},
	{"next command is not clipped", 55, 110, {0, 0, 255, 255}},
	{"empty clip draws nothing", 110, 15, {0, 0, 0, 0}},
	{"clip larger than the target", 110, 50, {255, 0, 0, 255}},
	{"clip outside the target", 110, 80, {0, 0, 0, 0}},
	{"picture top left", 140, 10, {255, 0, 0, 255}},
	{"picture top right", 160, 10, {0, 255, 0, 255}},
	{"picture bottom left", 140, 30, {0, 0, 255, 255}},
	{"picture half see-through", 160, 30, {128, 128, 128, 128}},
	{"part of a picture fills its rect", 190, 30, {0, 255, 0, 255}},
	{"rounded picture has no corner", 131, 51, {0, 0, 0, 0}},
	{"rounded picture inside", 140, 62, {255, 0, 0, 255}},
	{"picture inside its clip", 190, 60, {255, 0, 0, 255}},
	{"picture right of its clip", 210, 60, {0, 0, 0, 0}},
	{"faded picture", 240, 60, {128, 0, 0, 128}},
	{"missing picture draws nothing", 240, 10, {0, 0, 0, 0}},
	{"another picture", 175, 105, {255, 255, 0, 255}},
	{"shape over a picture", 165, 105, {0, 0, 255, 255}},
}

_run_chrome_pixels :: proc(h: ^Harness_State) -> bool {
	rend := new(chrome_render.Chrome_Renderer)
	defer free(rend)
	if !chrome_render.chrome_renderer_init(rend, h.device, h.queue, CHROME_TEST_W, CHROME_TEST_H, h.format) {
		fmt.println("[FAIL] Chrome: renderer init failed")
		return false
	}
	defer chrome_render.chrome_renderer_destroy(rend)

	pics: _Chrome_Pictures
	defer _chrome_pictures_destroy(&pics)
	if !_chrome_pictures_init(h, &pics) {
		fmt.println("[FAIL] Chrome: test pictures failed")
		return false
	}
	chrome_render.chrome_renderer_set_images(rend, {ctx = &pics, view = _chrome_picture_view})

	dl: draw_list.Ui_Draw_List
	draw_list.ui_draw_list_init(&dl)
	defer draw_list.ui_draw_list_destroy(&dl)
	_chrome_test_list(&dl)

	tex := contract.create_texture(h.device, CHROME_TEST_W, CHROME_TEST_H, h.format, contract.Gpu_Texture_Usage.Render_Attach | contract.Gpu_Texture_Usage.Copy_Src)
	view := contract.create_texture_view(tex)
	bytes_per_row := u32(CHROME_TEST_W * 4)
	buf_size := u64(bytes_per_row) * CHROME_TEST_H
	buf := contract.create_buffer(h.device, buf_size, contract.Gpu_Buffer_Usage.Map_Read | contract.Gpu_Buffer_Usage.Copy_Dst, false)
	defer {
		if rawptr(buf) != nil do contract.destroy_buffer(buf)
		if rawptr(view) != nil do contract.destroy_texture_view(view)
		if rawptr(tex) != nil do contract.destroy_texture(tex)
	}

	enc := contract.create_command_encoder(h.device)
	if rawptr(enc) == nil do return false
	if !chrome_render.chrome_renderer_encode(rend, enc, &dl, view) {
		contract.release_command_encoder(enc)
		fmt.println("[FAIL] Chrome: encode failed")
		return false
	}
	_encode_readback(enc, tex, buf, bytes_per_row, CHROME_TEST_W, CHROME_TEST_H)
	_submit_encoder(h, enc)

	got := _map_readback(h, buf, buf_size)
	if got == nil {
		fmt.println("[FAIL] Chrome: readback failed")
		return false
	}
	defer wgpu.BufferUnmap(wgpu.Buffer(rawptr(buf)))
	ok := true
	for probe in _CHROME_PROBES {
		at := probe.y * int(bytes_per_row) + probe.x * 4
		px := [4]u8{got[at], got[at + 1], got[at + 2], got[at + 3]}
		if h.format == .BGRA8_Unorm do px = px.bgra
		for c in 0 ..< 4 {
			if abs(int(px[c]) - int(probe.want[c])) <= CHROME_TEST_TOLERANCE do continue
			fmt.printfln("[FAIL] Chrome: %s: at %d,%d got %v want %v", probe.name, probe.x, probe.y, px, probe.want)
			ok = false
			break
		}
	}
	if ok do fmt.printfln("[PASS] Chrome: %d probes match", len(_CHROME_PROBES))
	return ok
}
