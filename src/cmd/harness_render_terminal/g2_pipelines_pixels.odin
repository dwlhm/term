package main

// Real-GPU pixel verification of the 4 G2 typed pipelines:
//   packages/composer/cmd/{quad, shadow, image, sprite}
// Proves every WGSL shader compiles on Metal/wgpu with 0 errors and produces the
// expected premultiplied pixels, interior shadow clip-out, rounded clip, and
// monochrome + polychrome emoji text.

import "core:fmt"
import "vendor:wgpu"

import contract "../../../packages/composer/backend"
import g2_image "../../../packages/composer/cmd/image"
import prim "../../../packages/composer/cmd/prim"
import g2_quad "../../../packages/composer/cmd/quad"
import g2_shadow "../../../packages/composer/cmd/shadow"
import g2_sprite "../../../packages/composer/cmd/sprite"

G2_TEST_W :: 256 // 1024-byte row (multiple of 256 for copy_texture_to_buffer)
G2_TEST_H :: 128

@(private = "file")
G2_FONT_DIR :: #directory + "/../../../packages/text/core/tests/fonts"
@(private = "file")
G2_FONT_SANS :: G2_FONT_DIR + "/NotoSans-Regular.ttf"
@(private = "file")
G2_FONT_EMOJI :: G2_FONT_DIR + "/NotoColorEmoji-subset.ttf"

_run_g2_pipelines_pixels :: proc(h: ^Harness_State) -> bool {
	screen := [2]f32{G2_TEST_W, G2_TEST_H}

	quad_p: g2_quad.Quad_Pipeline
	if !g2_quad.quad_pipeline_init(&quad_p, h.device, h.queue, h.format) {
		fmt.println("[FAIL] G2 pipelines: quad_pipeline_init failed")
		return false
	}
	defer g2_quad.quad_pipeline_destroy(&quad_p)

	shadow_p: g2_shadow.Shadow_Pipeline
	if !g2_shadow.shadow_pipeline_init(&shadow_p, h.device, h.queue, h.format) {
		fmt.println("[FAIL] G2 pipelines: shadow_pipeline_init failed")
		return false
	}
	defer g2_shadow.shadow_pipeline_destroy(&shadow_p)

	image_p: g2_image.Image_Pipeline
	if !g2_image.image_pipeline_init(&image_p, h.device, h.queue, h.format) {
		fmt.println("[FAIL] G2 pipelines: image_pipeline_init failed")
		return false
	}
	defer g2_image.image_pipeline_destroy(&image_p)

	shaper: g2_sprite.Text_Shaper
	fallbacks := [?]g2_sprite.Font_Source{{path = G2_FONT_EMOJI}}
	fonts := g2_sprite.Font_Set{
		weights   = #partial {.Regular = {path = G2_FONT_SANS}},
		fallbacks = fallbacks[:],
	}
	if err := g2_sprite.text_shaper_init(&shaper, fonts); err != .None {
		fmt.printfln("[FAIL] G2 pipelines: text_shaper_init failed: %v", err)
		return false
	}
	defer g2_sprite.text_shaper_destroy(&shaper)

	sprite_p: g2_sprite.Sprite_Pipeline
	if err := g2_sprite.sprite_init(&sprite_p, &shaper, h.device, h.queue, h.format); err != .None {
		fmt.printfln("[FAIL] G2 pipelines: sprite_init failed: %v", err)
		return false
	}
	defer g2_sprite.sprite_destroy(&sprite_p)

	// Solid premultiplied green 8x8 texture for Image test.
	img_tex, img_view := _g2_make_solid_texture(h, {0, 255, 0, 255})
	if rawptr(img_tex) == nil || rawptr(img_view) == nil {
		fmt.println("[FAIL] G2 pipelines: solid texture creation failed")
		return false
	}
	defer {
		contract.destroy_texture_view(img_view)
		contract.destroy_texture(img_tex)
	}

	// Render target + readback buffer.
	tex := contract.create_texture(h.device, G2_TEST_W, G2_TEST_H, h.format, .Render_Attach | .Copy_Src)
	if rawptr(tex) == nil {
		fmt.println("[FAIL] G2 pipelines: target texture failed")
		return false
	}
	defer contract.destroy_texture(tex)
	view := contract.create_texture_view(tex)
	if rawptr(view) == nil {
		fmt.println("[FAIL] G2 pipelines: target view failed")
		return false
	}
	defer contract.destroy_texture_view(view)

	bytes_per_row := u32(G2_TEST_W * 4)
	buf_size := u64(bytes_per_row) * G2_TEST_H
	buf := contract.create_buffer(h.device, buf_size, .Map_Read | .Copy_Dst, false)
	if rawptr(buf) == nil {
		fmt.println("[FAIL] G2 pipelines: readback buffer failed")
		return false
	}
	defer contract.destroy_buffer(buf)

	// 1. Shadow region (x: 0..128, y: 0..64):
	//    (a) Blurred shadow at box {16, 16, 32, 32}, radius 8, blur 12, spread 0, black alpha 1.
	//    (b) Sharp spread shadow at box {76, 16, 32, 32}, radius 0, blur 0, spread 4, red alpha 1.
	g2_shadow.shadow_pipeline_reset(&shadow_p)
	if g2_shadow.shadow_push(&shadow_p, {
		box    = {16, 16, 32, 32},
		radius = 8,
		blur   = 12,
		color  = {0, 0, 0, 1},
	}, screen) != .None {
		fmt.println("[FAIL] G2 pipelines: blurred shadow_push failed")
		return false
	}
	if g2_shadow.shadow_push(&shadow_p, {
		box    = {76, 16, 32, 32},
		radius = 0,
		blur   = 0,
		spread = 4,
		color  = {1, 0, 0, 1},
	}, screen) != .None {
		fmt.println("[FAIL] G2 pipelines: sharp shadow_push failed")
		return false
	}

	// 2. Quad region (x: 128..192, y: 0..64):
	//    Rounded box {136, 12, 48, 40}, radius 10, 4px blue border, red fill, clipped to x <= 170.
	g2_quad.quad_reset(&quad_p)
	if g2_quad.quad_push(&quad_p, {
		rect         = {136, 12, 48, 40},
		radii        = {10, 10, 10, 10},
		fill         = {1, 0, 0, 1},
		border_color = {0, 0, 1, 1},
		clip         = {rect = {136, 12, 34, 40}, radius = 10},
		border_width = 4,
		screen_size  = screen,
	}) != .None {
		fmt.println("[FAIL] G2 pipelines: quad_push failed")
		return false
	}
	//    Bevel region (x: 160..256, y: 64..128): a grey round box, half white on top and half
	//    black at the bottom, and the same bevel on a square box without a fill.
	bevel_boxes := [?]g2_quad.Quad_Instance{
		{rect = {160, 72, 40, 40}, radii = {10, 10, 10, 10}, fill = {0.5, 0.5, 0.5, 1}},
		{rect = {208, 72, 40, 40}},
	}
	for &q in bevel_boxes {
		q.top_highlight = {0.5, 0.5, 0.5, 0.5}
		q.bottom_shade = {0, 0, 0, 0.5}
		q.screen_size = screen
		if g2_quad.quad_push(&quad_p, q) != .None {
			fmt.println("[FAIL] G2 pipelines: bevel quad_push failed")
			return false
		}
	}
	//    Dashed rounded border region (x: 124..156, y: 68..88): green 2px dashed border, no fill.
	if g2_quad.quad_push(&quad_p, {
		rect         = {124, 68, 32, 20},
		radii        = {6, 6, 6, 6},
		border_color = {0, 1, 0, 1},
		border_width = 2,
		border_dash  = {6, 4},
		screen_size  = screen,
	}) != .None {
		fmt.println("[FAIL] G2 pipelines: dashed quad_push failed")
		return false
	}

	// 3. Image region (x: 192..256, y: 0..64):
	//    Green 8x8 texture drawn at {200, 12, 40, 40}, radius 12, opacity 0.5, clipped to x <= 230.
	g2_image.image_begin(&image_p, screen)
	if g2_image.image_push(&image_p, {key = 1, version = 1, view = img_view}, {
		rect    = {200, 12, 40, 40},
		uv      = g2_image.UV_FULL,
		radii   = {12, 12, 12, 12},
		clip    = {rect = {200, 12, 30, 40}, radius = 12},
		opacity = 0.5,
	}) != .None {
		fmt.println("[FAIL] G2 pipelines: image_push failed")
		return false
	}

	// 4. Sprite region (x: 0..256, y: 64..128):
	//    Monochrome white "A" + Color emoji "😀" at size 24 (density 1), clipped to x <= 120.
	if g2_sprite.sprite_begin(&sprite_p, G2_TEST_W, G2_TEST_H) != .None {
		fmt.println("[FAIL] G2 pipelines: sprite_begin failed")
		return false
	}
	text_range, text_err := g2_sprite.sprite_push_text(
		&sprite_p,
		"A 😀",
		{weight = .Regular, size_px = 28, density = 1},
		{16, 104},
		{1, 1, 1, 1},
		{rect = {0, 64, 120, 64}, radius = 0},
	)
	if text_err != .None {
		fmt.printfln("[FAIL] G2 pipelines: sprite_push_text failed: %v", text_err)
		return false
	}

	g2_shadow.shadow_flush(&shadow_p)
	g2_quad.quad_flush(&quad_p)
	g2_image.image_flush(&image_p)
	g2_sprite.sprite_flush(&sprite_p)

	enc := contract.create_command_encoder(h.device)
	if rawptr(enc) == nil do return false
	pass := contract.begin_render_pass(enc, view, {0, 0, 0, 0}, .Clear)
	if rawptr(pass) == nil {
		contract.release_command_encoder(enc)
		return false
	}
	g2_shadow.shadow_draw(&shadow_p, pass, 0, 2)
	if !g2_quad.quad_draw(&quad_p, pass, 0, 2 + len(bevel_boxes)) do fmt.println("[FAIL] G2 pipelines: quad_draw false")
	if !g2_image.image_draw(&image_p, pass, 0, 1) do fmt.println("[FAIL] G2 pipelines: image_draw false")
	g2_sprite.sprite_draw(&sprite_p, pass, text_range)
	contract.end_render_pass(pass)
	_encode_readback(enc, tex, buf, bytes_per_row, G2_TEST_W, G2_TEST_H)
	_submit_encoder(h, enc)

	got := _map_readback(h, buf, buf_size)
	if got == nil {
		fmt.println("[FAIL] G2 pipelines: readback map failed")
		return false
	}
	defer wgpu.BufferUnmap(wgpu.Buffer(rawptr(buf)))

	px_at :: proc(got: [^]u8, format: contract.Gpu_Format, x, y: int) -> [4]u8 {
		at := y * (G2_TEST_W * 4) + x * 4
		px := [4]u8{got[at], got[at + 1], got[at + 2], got[at + 3]}
		if format == .BGRA8_Unorm do px = px.bgra
		return px
	}

	ok := true
	check_eq :: proc(ok: ^bool, name: string, got, want: [4]u8, tol := 2) {
		for c in 0 ..< 4 {
			if abs(int(got[c]) - int(want[c])) > tol {
				fmt.printfln("[FAIL] G2 %s: got %v want %v", name, got, want)
				ok^ = false
				return
			}
		}
	}

	// Shadow checks: strict 0 inside border box, soft falloff outside, sharp spread rim.
	check_eq(&ok, "shadow blurred interior", px_at(got, h.format, 32, 32), {0, 0, 0, 0}, 0)
	blur_out := px_at(got, h.format, 50, 32) // 2px outside right edge (x=48) at sigma=6 -> alpha ~ 0.37 -> ~95
	if blur_out[3] < 60 || blur_out[3] > 140 {
		fmt.printfln("[FAIL] G2 shadow blurred edge alpha out of range: %v", blur_out)
		ok = false
	}
	check_eq(&ok, "shadow sharp interior", px_at(got, h.format, 92, 32), {0, 0, 0, 0}, 0)
	check_eq(&ok, "shadow sharp spread rim", px_at(got, h.format, 110, 32), {255, 0, 0, 255}, 2)
	check_eq(&ok, "shadow sharp outside spread", px_at(got, h.format, 114, 32), {0, 0, 0, 0}, 0)

	// Quad checks: corner outside radius = 0, border = blue, fill = red, outside clip = 0.
	check_eq(&ok, "quad rounded corner outside", px_at(got, h.format, 137, 13), {0, 0, 0, 0}, 0)
	check_eq(&ok, "quad border", px_at(got, h.format, 150, 14), {0, 0, 255, 255}, 2)
	check_eq(&ok, "quad fill", px_at(got, h.format, 152, 32), {255, 0, 0, 255}, 2)
	check_eq(&ok, "quad clipped outside", px_at(got, h.format, 176, 32), {0, 0, 0, 0}, 0)

	// Bevel checks: one pixel, full on the straight top and bottom, none on the sides.
	check_eq(&ok, "bevel top edge", px_at(got, h.format, 180, 72), {191, 191, 191, 255})
	check_eq(&ok, "bevel below the top edge", px_at(got, h.format, 180, 73), {128, 128, 128, 255})
	check_eq(&ok, "bevel bottom edge", px_at(got, h.format, 180, 111), {64, 64, 64, 255})
	check_eq(&ok, "bevel above the bottom edge", px_at(got, h.format, 180, 110), {128, 128, 128, 255})
	check_eq(&ok, "bevel left side", px_at(got, h.format, 160, 92), {128, 128, 128, 255})
	check_eq(&ok, "bevel right side", px_at(got, h.format, 199, 92), {128, 128, 128, 255})
	// Pixel centre at 45 degrees, 6.5 * sqrt(2) = 9.192 from the corner's centre: d = -0.808, so
	// rim = 0.692 and alpha = 0.5 * 0.692 * cos(45) = 0.245.
	check_eq(&ok, "bevel top left corner", px_at(got, h.format, 163, 75), {159, 159, 159, 255})
	check_eq(&ok, "bevel top right corner", px_at(got, h.format, 196, 75), {159, 159, 159, 255})
	check_eq(&ok, "bevel bottom left corner", px_at(got, h.format, 163, 108), {96, 96, 96, 255})
	check_eq(&ok, "bevel without fill, top", px_at(got, h.format, 228, 72), {128, 128, 128, 128})
	check_eq(&ok, "bevel without fill, bottom", px_at(got, h.format, 228, 111), {0, 0, 0, 128})
	check_eq(&ok, "bevel without fill, inside", px_at(got, h.format, 228, 92), {0, 0, 0, 0}, 0)

	// Image checks: corner outside radius = 0, premul 0.5 green inside, outside clip = 0.
	check_eq(&ok, "image rounded corner outside", px_at(got, h.format, 201, 13), {0, 0, 0, 0}, 0)
	check_eq(&ok, "image premul half green", px_at(got, h.format, 215, 32), {0, 128, 0, 128}, 2)
	check_eq(&ok, "image clipped outside", px_at(got, h.format, 235, 32), {0, 0, 0, 0}, 0)

	// Sprite checks: mono "A" has lit white pixels, color emoji has chromatic pixels, nothing past clip x=120.
	mono_lit := 0
	for y in 74 ..< 112 {
		for x in 14 ..< 40 {
			p := px_at(got, h.format, x, y)
			if p[0] > 120 && p[1] > 120 && p[2] > 120 && p[3] > 120 do mono_lit += 1
		}
	}
	if mono_lit < 10 {
		fmt.printfln("[FAIL] G2 sprite mono 'A' drew too few pixels: %d", mono_lit)
		ok = false
	}

	emoji_chromatic := 0
	for y in 72 ..< 116 {
		for x in 36 ..< 96 {
			p := px_at(got, h.format, x, y)
			if p[3] > 100 && (abs(int(p[0]) - int(p[2])) > 40 || abs(int(p[1]) - int(p[2])) > 40) {
				emoji_chromatic += 1
			}
		}
	}
	if emoji_chromatic < 10 {
		fmt.printfln("[FAIL] G2 sprite color emoji drew too few chromatic pixels: %d", emoji_chromatic)
		ok = false
	}

	check_eq(&ok, "sprite clipped outside", px_at(got, h.format, 130, 96), {0, 0, 0, 0}, 0)

	// Dashed rounded border: interior stays empty, top edge alternates between dashes and gaps.
	check_eq(&ok, "dashed border interior empty", px_at(got, h.format, 140, 78), {0, 0, 0, 0}, 0)
	dash_lit, dash_gap := 0, 0
	for x in 130 ..< 151 {
		px := px_at(got, h.format, x, 69)
		if px[1] > 200 && px[3] > 200 do dash_lit += 1
		else if px[3] == 0 do dash_gap += 1
	}
	if dash_lit < 4 || dash_gap < 3 {
		fmt.printfln("[FAIL] G2 dashed border: expected both dashes and gaps on top edge, got lit=%d gap=%d", dash_lit, dash_gap)
		ok = false
	}

	if ok do fmt.println("[PASS] G2 pipelines: quad, shadow, image, sprite (mono + color emoji) match")
	return ok
}

@(private = "file")
_g2_make_solid_texture :: proc(h: ^Harness_State, rgba: [4]u8) -> (tex: contract.Gpu_Texture, view: contract.Gpu_TextureView) {
	S :: 8
	pixels: [S * S][4]u8
	px := rgba
	if h.format == .BGRA8_Unorm do px = px.bgra
	for &p in pixels do p = px
	tex = contract.create_texture(h.device, S, S, h.format, .Copy_Dst | .Texture_Binding)
	if rawptr(tex) == nil do return nil, nil
	contract.write_texture(h.queue, tex, ([^]u8)(&pixels)[:size_of(pixels)], S, S)
	view = contract.create_texture_view(tex)
	if rawptr(view) == nil {
		contract.destroy_texture(tex)
		return nil, nil
	}
	return tex, view
}
