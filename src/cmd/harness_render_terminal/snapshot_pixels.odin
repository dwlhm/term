package main

// Pixel check of src/core/render/snapshot on the real GPU: a 2:1 copy keeps every
// part in place, averages thin lines, and takes nothing from outside its rect.

import "core:fmt"
import "vendor:wgpu"

import composer "../../../packages/composer"
import contract "../../../packages/composer/backend"
import snapshot "../../core/render/snapshot"

SNAPSHOT_TEST_SRC_W :: 1400
SNAPSHOT_TEST_SRC_H :: 1000
SNAPSHOT_TEST_X :: 60
SNAPSHOT_TEST_Y :: 20
SNAPSHOT_TEST_TOLERANCE :: 2

// The source rect is twice the largest snapshot, split in four: 1 px black/white columns
// at the top left, a flat colour in each other part. Outside the rect is magenta.
_snapshot_source_pixel :: proc(x, y: int) -> [4]u8 {
	rx, ry := x - SNAPSHOT_TEST_X, y - SNAPSHOT_TEST_Y
	if rx < 0 || ry < 0 || rx >= 2 * snapshot.SNAPSHOT_MAX_W || ry >= 2 * snapshot.SNAPSHOT_MAX_H {
		return {255, 0, 255, 255}
	}
	left, top := rx < snapshot.SNAPSHOT_MAX_W, ry < snapshot.SNAPSHOT_MAX_H
	switch {
	case left && top:
		return {255, 255, 255, 255} if rx % 2 == 0 else {0, 0, 0, 255}
	case top:
		return {10, 200, 30, 255}
	case left:
		return {220, 40, 90, 255}
	}
	return {0, 0, 0, 0}
}

// _snapshot_expected_pixel is skip on the seams, where two parts blend.
_snapshot_expected_pixel :: proc(x, y: int) -> (want: [4]u8, skip: bool) {
	half_w, half_h := snapshot.SNAPSHOT_MAX_W / 2, snapshot.SNAPSHOT_MAX_H / 2
	if x == half_w - 1 || x == half_w || y == half_h - 1 || y == half_h do return {}, true
	if x < half_w && y < half_h {
		// The first column has no left neighbour to average with.
		return {128, 128, 128, 255}, x == 0
	}
	return _snapshot_source_pixel(SNAPSHOT_TEST_X + 2 * x, SNAPSHOT_TEST_Y + 2 * y), false
}

_run_snapshot_pixels :: proc(h: ^Harness_State) -> bool {
	store: snapshot.Snapshot_Store
	if !snapshot.snapshot_store_init(&store, h.device, h.queue, h.format) {
		fmt.println("[FAIL] Snapshot: store init failed")
		return false
	}
	defer snapshot.snapshot_store_destroy(&store)

	pixels := make([]u8, SNAPSHOT_TEST_SRC_W * SNAPSHOT_TEST_SRC_H * 4)
	defer delete(pixels)
	for y in 0 ..< SNAPSHOT_TEST_SRC_H {
		for x in 0 ..< SNAPSHOT_TEST_SRC_W {
			p := _snapshot_source_pixel(x, y)
			copy(pixels[(y * SNAPSHOT_TEST_SRC_W + x) * 4:], p[:])
		}
	}
	src_usage := contract.Gpu_Texture_Usage.Copy_Dst | contract.Gpu_Texture_Usage.Texture_Binding
	src := composer.Composer_Layer{width = SNAPSHOT_TEST_SRC_W, height = SNAPSHOT_TEST_SRC_H}
	src.texture = contract.create_texture(h.device, src.width, src.height, h.format, src_usage)
	src.view = contract.create_texture_view(src.texture)
	defer {
		if rawptr(src.view) != nil do contract.destroy_texture_view(src.view)
		if rawptr(src.texture) != nil do contract.destroy_texture(src.texture)
	}
	contract.write_texture(h.queue, src.texture, pixels, src.width, src.height)

	w, height := u32(snapshot.SNAPSHOT_MAX_W), u32(snapshot.SNAPSHOT_MAX_H)
	bytes_per_row := w * 4 // a multiple of 256, as buffer copies need
	buf_size := u64(bytes_per_row) * u64(height)
	buf := contract.create_buffer(h.device, buf_size, contract.Gpu_Buffer_Usage.Map_Read | contract.Gpu_Buffer_Usage.Copy_Dst, false)
	defer if rawptr(buf) != nil do contract.destroy_buffer(buf)

	enc := contract.create_command_encoder(h.device)
	if rawptr(enc) == nil do return false
	rect := composer.rect_make(SNAPSHOT_TEST_X, SNAPSHOT_TEST_Y, f32(2 * w), f32(2 * height))
	if !snapshot.snapshot_capture(&store, enc, 1, &src, rect) {
		contract.release_command_encoder(enc)
		fmt.println("[FAIL] Snapshot: capture failed")
		return false
	}
	_encode_readback(enc, snapshot.snapshot_get(&store, 1).texture, buf, bytes_per_row, w, height)
	_submit_encoder(h, enc)

	got := _map_readback(h, buf, buf_size)
	if got == nil {
		fmt.println("[FAIL] Snapshot: readback failed")
		return false
	}
	defer wgpu.BufferUnmap(wgpu.Buffer(rawptr(buf)))
	bad, first_x, first_y := 0, -1, -1
	for y in 0 ..< int(height) {
		for x in 0 ..< int(w) {
			want, skip := _snapshot_expected_pixel(x, y)
			if skip do continue
			for c in 0 ..< 4 {
				if abs(int(got[y * int(bytes_per_row) + x * 4 + c]) - int(want[c])) <= SNAPSHOT_TEST_TOLERANCE do continue
				if bad == 0 do first_x, first_y = x, y
				bad += 1
				break
			}
		}
	}
	if bad > 0 {
		at := first_y * int(bytes_per_row) + first_x * 4
		want, _ := _snapshot_expected_pixel(first_x, first_y)
		fmt.printfln("[FAIL] Snapshot: %d wrong pixels, first at %d,%d: got %v want %v", bad, first_x, first_y, got[at:at + 4], want)
		return false
	}
	fmt.printfln("[PASS] Snapshot: %dx%d copy matches; one picture is %d bytes, the limit is %d", w, height, snapshot.snapshot_bytes(&store), snapshot.SNAPSHOT_MAX_BYTES)
	return true
}
