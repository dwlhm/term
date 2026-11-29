package composer_tests

// App layer pool: per-layer format, slot/VRAM quota, bucket reuse, degenerate sizes.

import "core:testing"

import composer "../"
import layer "../layer"
import contract "../../../src/core/render/contract"

@(private = "file")
_a_creates: int

@(private = "file")
_a_next_tex: uintptr = 0x4000

@(private = "file")
_a_next_view: uintptr = 0x5000

@(private = "file")
_a_device: contract.Gpu_Device = contract.Gpu_Device(rawptr(uintptr(0x9000)))

@(private = "file")
_a_create_texture :: proc(
	device: contract.Gpu_Device,
	width, height: u32,
	format: contract.Gpu_Format,
	usage: contract.Gpu_Texture_Usage,
) -> contract.Gpu_Texture {
	_a_creates += 1
	_a_next_tex += 1
	return contract.Gpu_Texture(rawptr(_a_next_tex))
}

@(private = "file")
_a_create_view :: proc(texture: contract.Gpu_Texture) -> contract.Gpu_TextureView {
	_a_next_view += 1
	return contract.Gpu_TextureView(rawptr(_a_next_view))
}

@(private = "file")
_a_destroy_texture :: proc(texture: contract.Gpu_Texture) {}

@(private = "file")
_a_destroy_view :: proc(view: contract.Gpu_TextureView) {}

@(private = "file")
_a_init :: proc() {
	_a_creates = 0
	contract.create_texture = _a_create_texture
	contract.create_texture_view = _a_create_view
	contract.destroy_texture = _a_destroy_texture
	contract.destroy_texture_view = _a_destroy_view
}

@test
test_app_layer_format_stored_and_realloc :: proc(t: ^testing.T) {
	_a_init()
	pool: layer.Layer_Pool
	layer.layer_pool_init(&pool, .BGRA8_Unorm)

	first, ok1 := layer.layer_pool_acquire(&pool, _a_device, 1, .Pixel_Buffer, 100, 100, .RGBA8_Unorm)
	testing.expect(t, ok1 && first != nil, "app acquire must succeed")
	testing.expect(t, first.format == .RGBA8_Unorm, "app layer must store its own format")
	testing.expect_value(t, _a_creates, 1)

	again, ok2 := layer.layer_pool_acquire(&pool, _a_device, 1, .Pixel_Buffer, 100, 100, .RGBA8_Unorm)
	testing.expect(t, ok2 && again == first, "same format must reuse slot")
	testing.expect_value(t, _a_creates, 1)

	changed, ok3 := layer.layer_pool_acquire(&pool, _a_device, 1, .Pixel_Buffer, 100, 100, .BGRA8_Unorm)
	testing.expect(t, ok3 && changed == first, "format change must reuse slot")
	testing.expect(t, changed.format == .BGRA8_Unorm, "new format must be stored")
	testing.expect_value(t, _a_creates, 2)
	layer.layer_pool_destroy(&pool)
}

@test
test_zero_format_uses_pool_default :: proc(t: ^testing.T) {
	_a_init()
	pool: layer.Layer_Pool
	layer.layer_pool_init(&pool, .BGRA8_Unorm)

	sys, ok1 := layer.layer_pool_acquire(&pool, _a_device, 1, .Terminal, 100, 100, .Undefined)
	testing.expect(t, ok1 && sys.format == .BGRA8_Unorm, "zero format must fall back to pool format")

	app, ok2 := layer.layer_pool_acquire(&pool, _a_device, 2, .Pixel_Buffer, 100, 100, .Undefined)
	testing.expect(t, ok2 && app.format == .BGRA8_Unorm, "app zero format must fall back too")
	layer.layer_pool_destroy(&pool)
}

@test
test_app_slot_quota_and_system_unaffected :: proc(t: ^testing.T) {
	_a_init()
	pool: layer.Layer_Pool
	layer.layer_pool_init(&pool, .BGRA8_Unorm)

	for i in 1..=8 {
		_, ok := layer.layer_pool_acquire(&pool, _a_device, composer.Layer_Id(i), .Pixel_Buffer, 100, 100, .RGBA8_Unorm)
		testing.expectf(t, ok, "app layer %d must fit in quota", i)
	}
	ninth, ok1 := layer.layer_pool_acquire(&pool, _a_device, 9, .Pixel_Buffer, 100, 100, .RGBA8_Unorm)
	testing.expect(t, !ok1 && ninth == nil, "ninth app layer must be rejected")

	sys, ok2 := layer.layer_pool_acquire(&pool, _a_device, 100, .Terminal, 100, 100, .Undefined)
	testing.expect(t, ok2 && sys != nil, "system layer must ignore app quota")
	testing.expect_value(t, layer.layer_pool_active_count(&pool), 9)
	layer.layer_pool_destroy(&pool)
}

@test
test_app_vram_quota_rejects_large_layer :: proc(t: ^testing.T) {
	_a_init()
	pool: layer.Layer_Pool
	layer.layer_pool_init(&pool, .BGRA8_Unorm)

	big, ok1 := layer.layer_pool_acquire(&pool, _a_device, 1, .Pixel_Buffer, 6000, 6000, .RGBA8_Unorm)
	testing.expect(t, !ok1 && big == nil, "app texture above 128 MiB must be rejected")
	testing.expect_value(t, _a_creates, 0)

	mid, ok2 := layer.layer_pool_acquire(&pool, _a_device, 2, .Pixel_Buffer, 5000, 5000, .RGBA8_Unorm)
	testing.expect(t, ok2 && mid != nil, "100 MiB app texture must fit")
	extra, ok3 := layer.layer_pool_acquire(&pool, _a_device, 3, .Pixel_Buffer, 5000, 5000, .RGBA8_Unorm)
	testing.expect(t, !ok3 && extra == nil, "cumulative app bytes above 128 MiB must be rejected")
	testing.expect_value(t, _a_creates, 1)

	layer.layer_pool_release(&pool, 2)
	again, ok4 := layer.layer_pool_acquire(&pool, _a_device, 3, .Pixel_Buffer, 5000, 5000, .RGBA8_Unorm)
	testing.expect(t, ok4 && again != nil, "release must return app VRAM budget")
	layer.layer_pool_destroy(&pool)
}

@test
test_app_room_matches_acquire :: proc(t: ^testing.T) {
	_a_init()
	pool: layer.Layer_Pool
	layer.layer_pool_init(&pool, .BGRA8_Unorm)

	testing.expect(t, layer.layer_pool_app_room(&pool, 100, 100, .RGBA8_Unorm), "empty pool has room")
	_, ok1 := layer.layer_pool_acquire(&pool, _a_device, 1, .Pixel_Buffer, 5000, 5000, .RGBA8_Unorm)
	testing.expect(t, ok1, "first 100 MiB app layer must fit")
	testing.expect(t, !layer.layer_pool_app_room(&pool, 5000, 5000, .RGBA8_Unorm), "second big layer has no room")
	testing.expect(t, layer.layer_pool_app_room(&pool, 100, 100, .RGBA8_Unorm), "small layer still has room")
	testing.expect(t, !layer.layer_pool_app_room(&pool, 1, 300, .RGBA8_Unorm), "degenerate layer has no room")

	_, ok2 := layer.layer_pool_acquire(&pool, _a_device, 2, .Pixel_Buffer, 5000, 5000, .RGBA8_Unorm)
	testing.expect(t, !ok2, "acquire must agree with app_room")
	layer.layer_pool_destroy(&pool)
}

@test
test_bucket_reuse_avoids_texture_churn :: proc(t: ^testing.T) {
	_a_init()
	pool: layer.Layer_Pool
	layer.layer_pool_init(&pool, .BGRA8_Unorm)

	first, ok1 := layer.layer_pool_acquire(&pool, _a_device, 1, .Pixel_Buffer, 100, 100, .RGBA8_Unorm)
	testing.expect(t, ok1, "first acquire must succeed")
	testing.expect_value(t, first.cap_width, u32(256))
	testing.expect_value(t, _a_creates, 1)

	same, ok2 := layer.layer_pool_acquire(&pool, _a_device, 1, .Pixel_Buffer, 200, 150, .RGBA8_Unorm)
	testing.expect(t, ok2 && same == first, "same bucket must reuse texture")
	testing.expect_value(t, same.width, u32(200))
	testing.expect_value(t, _a_creates, 1)

	cross, ok3 := layer.layer_pool_acquire(&pool, _a_device, 1, .Pixel_Buffer, 300, 300, .RGBA8_Unorm)
	testing.expect(t, ok3 && cross == first, "bucket crossing must reuse slot")
	testing.expect_value(t, cross.cap_width, u32(512))
	testing.expect_value(t, cross.version, u32(2))
	testing.expect_value(t, _a_creates, 2)
	layer.layer_pool_destroy(&pool)
}

@test
test_app_rejects_degenerate_size_system_keeps_1px :: proc(t: ^testing.T) {
	_a_init()
	pool: layer.Layer_Pool
	layer.layer_pool_init(&pool, .BGRA8_Unorm)

	thin, ok1 := layer.layer_pool_acquire(&pool, _a_device, 1, .Pixel_Buffer, 1, 300, .RGBA8_Unorm)
	testing.expect(t, !ok1 && thin == nil, "1x300 app layer must be rejected")
	zero, ok2 := layer.layer_pool_acquire(&pool, _a_device, 2, .Pixel_Buffer, 0, 0, .RGBA8_Unorm)
	testing.expect(t, !ok2 && zero == nil, "0x0 app layer must be rejected")
	testing.expect_value(t, _a_creates, 0)

	sys, ok3 := layer.layer_pool_acquire(&pool, _a_device, 3, .Terminal, 1, 1, .Undefined)
	testing.expect(t, ok3 && sys != nil, "system 1x1 layer must still work")
	testing.expect_value(t, sys.width, u32(1))
	testing.expect_value(t, _a_creates, 1)
	layer.layer_pool_destroy(&pool)
}

@test
test_kind_change_moves_app_quota :: proc(t: ^testing.T) {
	_a_init()
	pool: layer.Layer_Pool
	layer.layer_pool_init(&pool, .BGRA8_Unorm)

	first, ok1 := layer.layer_pool_acquire(&pool, _a_device, 1, .Pixel_Buffer, 100, 100, .RGBA8_Unorm)
	testing.expect(t, ok1 && first != nil, "app acquire must succeed")

	sys, ok2 := layer.layer_pool_acquire(&pool, _a_device, 1, .Terminal, 100, 100, .RGBA8_Unorm)
	testing.expect(t, ok2 && sys == first && sys.kind == .Terminal, "app slot must become a system slot")

	for i in 2..=9 {
		_, ok := layer.layer_pool_acquire(&pool, _a_device, composer.Layer_Id(i), .Pixel_Buffer, 100, 100, .RGBA8_Unorm)
		testing.expectf(t, ok, "app layer %d must fit after release", i)
	}
	back, ok3 := layer.layer_pool_acquire(&pool, _a_device, 1, .Pixel_Buffer, 100, 100, .RGBA8_Unorm)
	testing.expect(t, !ok3 && back == nil, "reclaimed quota must not allow a ninth app layer")

	layer.layer_pool_release(&pool, 2)
	reused, ok4 := layer.layer_pool_acquire(&pool, _a_device, 1, .Pixel_Buffer, 100, 100, .RGBA8_Unorm)
	testing.expect(t, ok4 && reused == first, "app slot must be reusable after releasing another app")
	layer.layer_pool_destroy(&pool)
}

@test
test_release_frees_app_slot :: proc(t: ^testing.T) {
	_a_init()
	pool: layer.Layer_Pool
	layer.layer_pool_init(&pool, .BGRA8_Unorm)

	for i in 1..=8 {
		_, ok := layer.layer_pool_acquire(&pool, _a_device, composer.Layer_Id(i), .Pixel_Buffer, 100, 100, .RGBA8_Unorm)
		testing.expectf(t, ok, "app layer %d must fit", i)
	}
	_, ok1 := layer.layer_pool_acquire(&pool, _a_device, 9, .Pixel_Buffer, 100, 100, .RGBA8_Unorm)
	testing.expect(t, !ok1, "ninth app layer must be rejected")

	layer.layer_pool_release(&pool, 3)
	ninth, ok2 := layer.layer_pool_acquire(&pool, _a_device, 9, .Pixel_Buffer, 100, 100, .RGBA8_Unorm)
	testing.expect(t, ok2 && ninth != nil, "released app slot must be reusable")
	testing.expect_value(t, layer.layer_pool_active_count(&pool), 8)
	layer.layer_pool_destroy(&pool)
}
