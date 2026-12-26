package main

// Pixel check of every Gpu_Blend_Mode on the real GPU: one flat colour drawn over
// another, compared with the blend equation worked out by hand.

import "core:fmt"
import "vendor:wgpu"

import contract "../../../packages/composer/backend"

BLEND_TEST_W :: 64 // a 256-byte row, as buffer copies need
BLEND_TEST_H :: 4
BLEND_TEST_TOLERANCE :: 2

// Target before the draw.
BLEND_TEST_CLEAR :: [4]f64{0, 0, 0.5, 0.5}

// The fragment colour is {0.5, 0.25, 0, 0.5}.
BLEND_TEST_WGSL :: `
@vertex
fn vs_main(@builtin(vertex_index) i: u32) -> @builtin(position) vec4<f32> {
	let corner = vec2<f32>(f32((i << 1u) & 2u), f32(i & 2u));
	return vec4<f32>(corner * 2.0 - 1.0, 0.0, 1.0);
}

@fragment
fn fs_main() -> @location(0) vec4<f32> {
	return vec4<f32>(0.5, 0.25, 0.0, 0.5);
}
`

_BLEND_WANT := [contract.Gpu_Blend_Mode][4]u8{
	.Opaque        = {128, 64, 0, 128},  // src
	.Alpha_Blend   = {64, 32, 64, 191},  // rgb: src * src.a + dst * (1 - src.a); a: src.a + dst.a * (1 - src.a)
	.Premultiplied = {128, 64, 64, 191}, // src + dst * (1 - src.a)
}

_run_blend_pixels :: proc(h: ^Harness_State) -> bool {
	shader := contract.create_shader_module(h.device, BLEND_TEST_WGSL)
	if rawptr(shader) == nil {
		fmt.println("[FAIL] Blend: shader failed")
		return false
	}
	defer contract.destroy_shader_module(shader)

	ok := true
	for want, mode in _BLEND_WANT {
		got, drawn := _blend_pixel(h, shader, mode)
		if !drawn {
			fmt.printfln("[FAIL] Blend %v: draw or readback failed", mode)
			ok = false
			continue
		}
		for c in 0 ..< 4 {
			if abs(int(got[c]) - int(want[c])) <= BLEND_TEST_TOLERANCE do continue
			fmt.printfln("[FAIL] Blend %v: got %v want %v", mode, got, want)
			ok = false
			break
		}
	}
	if ok do fmt.printfln("[PASS] Blend: %d modes match", len(_BLEND_WANT))
	return ok
}

// _blend_pixel draws the test colour with mode over the clear colour and reads one pixel, as RGBA.
_blend_pixel :: proc(h: ^Harness_State, shader: contract.Gpu_ShaderModule, mode: contract.Gpu_Blend_Mode) -> (px: [4]u8, ok: bool) {
	pipeline := contract.create_render_pipeline(
		h.device, shader, "vs_main", shader, "fs_main", nil, h.format, mode, .Triangle_List,
	)
	if rawptr(pipeline) == nil do return
	defer contract.destroy_render_pipeline(pipeline)

	tex := contract.create_texture(h.device, BLEND_TEST_W, BLEND_TEST_H, h.format, contract.Gpu_Texture_Usage.Render_Attach | contract.Gpu_Texture_Usage.Copy_Src)
	if rawptr(tex) == nil do return
	defer contract.destroy_texture(tex)
	view := contract.create_texture_view(tex)
	if rawptr(view) == nil do return
	defer contract.destroy_texture_view(view)

	bytes_per_row := u32(BLEND_TEST_W * 4)
	buf_size := u64(bytes_per_row) * BLEND_TEST_H
	buf := contract.create_buffer(h.device, buf_size, contract.Gpu_Buffer_Usage.Map_Read | contract.Gpu_Buffer_Usage.Copy_Dst, false)
	if rawptr(buf) == nil do return
	defer contract.destroy_buffer(buf)

	enc := contract.create_command_encoder(h.device)
	if rawptr(enc) == nil do return
	pass := contract.begin_render_pass(enc, view, BLEND_TEST_CLEAR, .Clear)
	if rawptr(pass) == nil {
		contract.release_command_encoder(enc)
		return
	}
	contract.render_set_pipeline(pass, pipeline)
	contract.render_draw(pass, 3, 1)
	contract.end_render_pass(pass)
	_encode_readback(enc, tex, buf, bytes_per_row, BLEND_TEST_W, BLEND_TEST_H)
	_submit_encoder(h, enc)

	got := _map_readback(h, buf, buf_size)
	if got == nil do return
	defer wgpu.BufferUnmap(wgpu.Buffer(rawptr(buf)))
	at := (BLEND_TEST_H / 2) * int(bytes_per_row) + (BLEND_TEST_W / 2) * 4
	px = {got[at], got[at + 1], got[at + 2], got[at + 3]}
	if h.format == .BGRA8_Unorm do px = px.bgra
	return px, true
}
