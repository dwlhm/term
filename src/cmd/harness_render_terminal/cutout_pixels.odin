package main

// Pixel check of the terminal cutout on the real GPU: its rects become transparent, the rest
// of the target stays, and rects past the target's edges are cut to it.

import "core:fmt"
import "vendor:wgpu"

import contract "../../../packages/composer/backend"
import terminal_render "../../core/render/terminal"

CUTOUT_TEST_W :: 64 // a 256-byte row, as buffer copies need
CUTOUT_TEST_H :: 32

_run_cutout_pixels :: proc(h: ^Harness_State) -> bool {
	pipes: terminal_render.Terminal_Pipelines
	defer terminal_render.terminal_pipelines_destroy(&pipes)
	if !terminal_render.terminal_pipelines_init(&pipes, h.device, h.format) {
		fmt.println("[FAIL] Cutout: pipelines failed")
		return false
	}
	tex := contract.create_texture(h.device, CUTOUT_TEST_W, CUTOUT_TEST_H, h.format, contract.Gpu_Texture_Usage.Render_Attach | contract.Gpu_Texture_Usage.Copy_Src)
	if rawptr(tex) == nil do return false
	defer contract.destroy_texture(tex)
	view := contract.create_texture_view(tex)
	if rawptr(view) == nil do return false
	defer contract.destroy_texture_view(view)

	bytes_per_row := u32(CUTOUT_TEST_W * 4)
	buf_size := u64(bytes_per_row) * CUTOUT_TEST_H
	buf := contract.create_buffer(h.device, buf_size, contract.Gpu_Buffer_Usage.Map_Read | contract.Gpu_Buffer_Usage.Copy_Dst, false)
	if rawptr(buf) == nil do return false
	defer contract.destroy_buffer(buf)

	enc := contract.create_command_encoder(h.device)
	if rawptr(enc) == nil do return false
	pass := contract.begin_render_pass(enc, view, {1, 1, 1, 1}, .Clear)
	if rawptr(pass) == nil {
		contract.release_command_encoder(enc)
		return false
	}
	contract.end_render_pass(pass)
	rects := [?][4]f32{{8, 4, 10, 6}, {60, 28, 100, 100}, {-5, -5, 6, 6}, {200, 0, 10, 10}, {30, 10, 0, 5}}
	terminal_render.terminal_cutout_encode(&pipes, enc, view, rects[:], CUTOUT_TEST_W, CUTOUT_TEST_H)
	_encode_readback(enc, tex, buf, bytes_per_row, CUTOUT_TEST_W, CUTOUT_TEST_H)
	_submit_encoder(h, enc)

	got := _map_readback(h, buf, buf_size)
	if got == nil {
		fmt.println("[FAIL] Cutout: readback failed")
		return false
	}
	defer wgpu.BufferUnmap(wgpu.Buffer(rawptr(buf)))
	for y in 0 ..< CUTOUT_TEST_H {
		for x in 0 ..< CUTOUT_TEST_W {
			cut := false
			for r in rects {
				px, py := f32(x) + 0.5, f32(y) + 0.5
				cut ||= px > r[0] && px < r[0] + r[2] && py > r[1] && py < r[1] + r[3]
			}
			want: u8 = 0 if cut else 255
			at := y * int(bytes_per_row) + x * 4
			for c in 0 ..< 4 {
				if got[at + c] == want do continue
				fmt.printfln("[FAIL] Cutout: pixel (%d, %d) channel %d is %d, want %d", x, y, c, got[at + c], want)
				return false
			}
		}
	}
	fmt.println("[PASS] Cutout: only its rects are transparent")
	return true
}
