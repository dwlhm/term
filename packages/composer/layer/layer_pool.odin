package layer

// Bounded backing surface pool for the OS-Style Layer Compositor Architecture.
// Imports only base:runtime, the render contract, and packages/composer.

import "base:runtime"
import contract "../../../src/core/render/contract"
import composer "../"

MAX_COMPOSER_LAYERS :: 16

Layer_Pool :: struct {
	layers:       [MAX_COMPOSER_LAYERS]composer.Composer_Layer,
	color_format: contract.Gpu_Format,
	depth_format: contract.Gpu_Format,
	count:        int,
	app_count:    int,
	app_bytes:    u64,
}

layer_pool_init :: proc(pool: ^Layer_Pool, color_format: contract.Gpu_Format, depth_format: contract.Gpu_Format = .Depth24Plus) {
	if pool == nil do return
	pool.layers = {}
	pool.color_format = color_format
	pool.depth_format = depth_format
	pool.count = 0
	pool.app_count = 0
	pool.app_bytes = 0
}

layer_pool_destroy :: proc(pool: ^Layer_Pool) {
	if pool == nil do return
	for i in 0..<MAX_COMPOSER_LAYERS {
		_free_slot(pool, &pool.layers[i])
	}
	pool.app_bytes = 0
}

layer_pool_acquire :: proc(
	pool: ^Layer_Pool,
	device: contract.Gpu_Device,
	id: composer.Layer_Id,
	kind: composer.Layer_Kind,
	width, height: u32,
	format: contract.Gpu_Format,
	need_depth: bool = false,
) -> (^composer.Composer_Layer, bool) {
	if pool == nil || rawptr(device) == nil do return nil, false
	if kind == .Pixel_Buffer && (width <= 1 || height <= 1) do return nil, false

	fmt := format
	if fmt == .Undefined do fmt = pool.color_format
	cap_w := composer.composer_quantize_layer_cap(0, width)
	cap_h := composer.composer_quantize_layer_cap(0, height)

	for i in 0..<MAX_COMPOSER_LAYERS {
		layer := &pool.layers[i]
		if layer.in_use && layer.id == id {
			return _reuse_layer(pool, layer, device, kind, fmt, width, height, need_depth)
		}
	}
	return _acquire_free(pool, device, id, kind, fmt, width, height, cap_w, cap_h, need_depth)
}

layer_pool_app_room :: proc "contextless" (
	pool: ^Layer_Pool,
	width, height: u32,
	format: contract.Gpu_Format,
) -> bool {
	if pool == nil || width <= 1 || height <= 1 do return false
	fmt := format
	if fmt == .Undefined do fmt = pool.color_format
	cap_w := composer.composer_quantize_layer_cap(0, width)
	cap_h := composer.composer_quantize_layer_cap(0, height)
	bytes := _layer_bytes(cap_w, cap_h, fmt, pool.depth_format, false)
	return _quota_ok(pool, 0, false, bytes, true)
}

layer_pool_release :: proc(pool: ^Layer_Pool, id: composer.Layer_Id) {
	if pool == nil do return
	for i in 0..<MAX_COMPOSER_LAYERS {
		layer := &pool.layers[i]
		if layer.in_use && layer.id == id {
			_free_slot(pool, layer)
			return
		}
	}
}

layer_pool_mark_dirty :: proc(pool: ^Layer_Pool, id: composer.Layer_Id, dirty: bool = true) {
	if pool == nil do return
	for i in 0..<MAX_COMPOSER_LAYERS {
		layer := &pool.layers[i]
		if layer.in_use && layer.id == id {
			layer.is_dirty = dirty
			return
		}
	}
}

layer_pool_is_dirty :: proc(pool: ^Layer_Pool, id: composer.Layer_Id) -> bool {
	if pool == nil do return false
	for i in 0..<MAX_COMPOSER_LAYERS {
		layer := &pool.layers[i]
		if layer.in_use && layer.id == id do return layer.is_dirty
	}
	return false
}

layer_pool_get :: proc(pool: ^Layer_Pool, id: composer.Layer_Id) -> ^composer.Composer_Layer {
	if pool == nil do return nil
	for i in 0..<MAX_COMPOSER_LAYERS {
		layer := &pool.layers[i]
		if layer.in_use && layer.id == id do return layer
	}
	return nil
}

layer_pool_active_count :: proc(pool: ^Layer_Pool) -> int {
	if pool == nil do return 0
	return pool.count
}

_reuse_layer :: proc(
	pool: ^Layer_Pool,
	layer: ^composer.Composer_Layer,
	device: contract.Gpu_Device,
	kind: composer.Layer_Kind,
	fmt: contract.Gpu_Format,
	width, height: u32,
	need_depth: bool,
) -> (^composer.Composer_Layer, bool) {
	p := _plan_reuse(pool, layer, kind, fmt, width, height, need_depth)
	if !p.ok do return nil, false

	if !p.realloc {
		_release_quota(pool, layer, p.was_app)
		if p.now_app do _add_quota(pool, p.new_bytes)
		layer.kind = kind
		if layer.width != width || layer.height != height do _set_geometry(layer, width, height)
		return layer, true
	}

	_release_quota(pool, layer, p.was_app)
	_destroy_layer_gpu_resources(layer)
	if !_allocate_layer_gpu_resources(layer, device, p.cap_w, p.cap_h, fmt, pool.depth_format, need_depth) {
		_zero_slot(pool, layer)
		return nil, false
	}
	if p.now_app do _add_quota(pool, p.new_bytes)
	layer.format = fmt
	_set_geometry(layer, width, height)
	layer.version += 1
	return layer, true
}

_acquire_free :: proc(
	pool: ^Layer_Pool,
	device: contract.Gpu_Device,
	id: composer.Layer_Id,
	kind: composer.Layer_Kind,
	fmt: contract.Gpu_Format,
	width, height, cap_w, cap_h: u32,
	need_depth: bool,
) -> (^composer.Composer_Layer, bool) {
	free_slot, slot_idx := _find_free(pool)
	if free_slot == nil do return nil, false

	bytes := _layer_bytes(cap_w, cap_h, fmt, pool.depth_format, need_depth)
	now_app := kind == .Pixel_Buffer
	if !_quota_ok(pool, 0, false, bytes, now_app) do return nil, false

	_destroy_layer_gpu_resources(free_slot)
	free_slot^ = {}
	if !_allocate_layer_gpu_resources(free_slot, device, cap_w, cap_h, fmt, pool.depth_format, need_depth) {
		return nil, false
	}
	_init_slot(free_slot, id, kind, fmt, width, height, slot_idx)
	if now_app do _add_quota(pool, bytes)
	pool.count += 1
	return free_slot, true
}
