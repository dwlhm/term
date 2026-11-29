package layer

// GPU resource helpers for the bounded layer pool.
// Imports only base:runtime, the render contract, and packages/composer.

import "base:runtime"
import contract "../../../src/core/render/contract"
import composer "../"

_destroy_layer_gpu_resources :: proc(layer: ^composer.Composer_Layer) {
	if layer == nil do return

	if contract.destroy_texture_view != nil && rawptr(layer.depth_view) != nil {
		contract.destroy_texture_view(layer.depth_view)
	}
	layer.depth_view = contract.Gpu_TextureView(nil)

	if contract.destroy_texture != nil && rawptr(layer.depth_texture) != nil {
		contract.destroy_texture(layer.depth_texture)
	}
	layer.depth_texture = contract.Gpu_Texture(nil)

	if contract.destroy_texture_view != nil && rawptr(layer.view) != nil {
		contract.destroy_texture_view(layer.view)
	}
	layer.view = contract.Gpu_TextureView(nil)

	if contract.destroy_texture != nil && rawptr(layer.texture) != nil {
		contract.destroy_texture(layer.texture)
	}
	layer.texture = contract.Gpu_Texture(nil)

	layer.has_depth = false
}

_allocate_layer_gpu_resources :: proc(
	layer: ^composer.Composer_Layer,
	device: contract.Gpu_Device,
	width, height: u32,
	color_format, depth_format: contract.Gpu_Format,
	need_depth: bool,
) -> bool {
	if layer == nil || rawptr(device) == nil do return false
	if contract.create_texture == nil || contract.create_texture_view == nil do return false

	color_usage := contract.Gpu_Texture_Usage.Render_Attach |
	               contract.Gpu_Texture_Usage.Texture_Binding |
	               contract.Gpu_Texture_Usage.Copy_Src |
	               contract.Gpu_Texture_Usage.Copy_Dst

	color_tex := contract.create_texture(device, width, height, color_format, color_usage)
	if rawptr(color_tex) == nil do return false

	color_view := contract.create_texture_view(color_tex)
	if rawptr(color_view) == nil {
		if contract.destroy_texture != nil do contract.destroy_texture(color_tex)
		return false
	}

	if need_depth && !_allocate_depth(layer, device, width, height, depth_format) {
		if contract.destroy_texture_view != nil do contract.destroy_texture_view(color_view)
		if contract.destroy_texture != nil do contract.destroy_texture(color_tex)
		return false
	}

	layer.texture = color_tex
	layer.view = color_view
	layer.has_depth = need_depth
	layer.cap_width = width
	layer.cap_height = height
	return true
}

_allocate_depth :: proc(
	layer: ^composer.Composer_Layer,
	device: contract.Gpu_Device,
	width, height: u32,
	depth_format: contract.Gpu_Format,
) -> bool {
	usage := contract.Gpu_Texture_Usage.Render_Attach
	tex := contract.create_texture(device, width, height, depth_format, usage)
	if rawptr(tex) == nil do return false

	view := contract.create_texture_view(tex)
	if rawptr(view) == nil {
		if contract.destroy_texture != nil do contract.destroy_texture(tex)
		return false
	}
	layer.depth_texture = tex
	layer.depth_view = view
	return true
}

_set_geometry :: proc(layer: ^composer.Composer_Layer, width, height: u32) {
	layer.width = width
	layer.height = height
	layer.dest_rect = composer.rect_make(layer.dest_rect.x, layer.dest_rect.y, f32(width), f32(height))
	layer.scissor_rect = composer.rect_make(layer.scissor_rect.x, layer.scissor_rect.y, f32(width), f32(height))
	layer.is_dirty = true
}

_init_slot :: proc(
	layer: ^composer.Composer_Layer,
	id: composer.Layer_Id,
	kind: composer.Layer_Kind,
	fmt: contract.Gpu_Format,
	width, height: u32,
	slot_index: int,
) {
	layer.id = id
	layer.slot_index = slot_index
	layer.kind = kind
	layer.format = fmt
	layer.dest_rect = composer.rect_make(0, 0, f32(width), f32(height))
	layer.scissor_rect = composer.rect_make(0, 0, f32(width), f32(height))
	layer.is_dirty = true
	layer.opacity = 1.0
	layer.version = 1
	layer.in_use = true
	_set_geometry(layer, width, height)
}

_format_bytes :: proc "contextless" (format: contract.Gpu_Format) -> u64 {
	switch format {
	case .R8_Unorm:
		return 1
	case .BGRA8_Unorm, .RGBA8_Unorm, .Depth24Plus, .Depth32_Float:
		return 4
	case .Undefined:
		return 0
	}
	return 0
}

_layer_bytes :: proc "contextless" (
	width, height: u32,
	color_format, depth_format: contract.Gpu_Format,
	need_depth: bool,
) -> u64 {
	bytes := _format_bytes(color_format)
	if need_depth do bytes += _format_bytes(depth_format)
	return u64(width) * u64(height) * bytes
}

_find_free :: proc(pool: ^Layer_Pool) -> (^composer.Composer_Layer, int) {
	for i in 0..<MAX_COMPOSER_LAYERS {
		if !pool.layers[i].in_use do return &pool.layers[i], i
	}
	return nil, -1
}

_release_quota :: proc(pool: ^Layer_Pool, layer: ^composer.Composer_Layer, was_app: bool) {
	if !was_app do return
	bytes := _layer_bytes(layer.cap_width, layer.cap_height, layer.format, pool.depth_format, layer.has_depth)
	if pool.app_bytes >= bytes {
		pool.app_bytes -= bytes
	} else {
		pool.app_bytes = 0
	}
	if pool.app_count > 0 do pool.app_count -= 1
}

Reuse_Plan :: struct {
	cap_w, cap_h: u32,
	realloc:      bool,
	old_bytes:    u64,
	new_bytes:    u64,
	was_app:      bool,
	now_app:      bool,
	ok:           bool,
}

_plan_reuse :: proc "contextless" (
	pool: ^Layer_Pool,
	layer: ^composer.Composer_Layer,
	kind: composer.Layer_Kind,
	fmt: contract.Gpu_Format,
	width, height: u32,
	need_depth: bool,
) -> Reuse_Plan {
	cap_w := composer.composer_quantize_layer_cap(layer.cap_width, width)
	cap_h := composer.composer_quantize_layer_cap(layer.cap_height, height)
	p := Reuse_Plan{
		cap_w = cap_w,
		cap_h = cap_h,
		realloc = cap_w != layer.cap_width || cap_h != layer.cap_height ||
		          layer.format != fmt || layer.has_depth != need_depth,
		was_app = layer.kind == .Pixel_Buffer,
		now_app = kind == .Pixel_Buffer,
	}
	p.old_bytes = _layer_bytes(layer.cap_width, layer.cap_height, layer.format, pool.depth_format, layer.has_depth)
	bytes_w, bytes_h := cap_w, cap_h
	if !p.realloc {
		bytes_w, bytes_h = layer.cap_width, layer.cap_height
	}
	p.new_bytes = _layer_bytes(bytes_w, bytes_h, fmt, pool.depth_format, need_depth)
	p.ok = _quota_ok(pool, p.old_bytes, p.was_app, p.new_bytes, p.now_app)
	return p
}

_add_quota :: proc(pool: ^Layer_Pool, bytes: u64) {
	pool.app_count += 1
	pool.app_bytes += bytes
}

_quota_ok :: proc "contextless" (
	pool: ^Layer_Pool,
	old_bytes: u64,
	was_app: bool,
	new_bytes: u64,
	now_app: bool,
) -> bool {
	count := pool.app_count
	bytes := pool.app_bytes
	if was_app {
		if count > 0 do count -= 1
		if bytes >= old_bytes {
			bytes -= old_bytes
		} else {
			bytes = 0
		}
	}
	if now_app {
		if count >= composer.COMPOSER_APP_LAYERS do return false
		count += 1
		bytes += new_bytes
		if bytes > composer.COMPOSER_APP_VRAM do return false
	}
	return true
}

_zero_slot :: proc(pool: ^Layer_Pool, layer: ^composer.Composer_Layer) {
	layer^ = {}
	pool.count -= 1
	if pool.count < 0 do pool.count = 0
}

_free_slot :: proc(pool: ^Layer_Pool, layer: ^composer.Composer_Layer) {
	if layer == nil || !layer.in_use do return
	_release_quota(pool, layer, layer.kind == .Pixel_Buffer)
	_destroy_layer_gpu_resources(layer)
	_zero_slot(pool, layer)
}
