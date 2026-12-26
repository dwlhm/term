package snapshot

// Small, still copies of layer textures, kept by key after the layer has moved on
// to other content (the Overview's cards).
//
// Invariants:
// 1. Imports ONLY packages/composer and its GPU backend interface.
// 2. At most SNAPSHOT_CAP pictures of at most SNAPSHOT_MAX_W x SNAPSHOT_MAX_H: the
//    GPU memory has a fixed ceiling (SNAPSHOT_MAX_BYTES). When full, the picture
//    captured longest ago makes room.
// 3. No heap allocation.

import contract "../../../../packages/composer/backend"
import composer "../../../../packages/composer"

SNAPSHOT_WGSL :: #load("composer_snapshot.wgsl", string)

SNAPSHOT_CAP       :: 32
SNAPSHOT_MAX_W     :: 640
SNAPSHOT_MAX_H     :: 480
SNAPSHOT_MAX_BYTES :: SNAPSHOT_CAP * SNAPSHOT_MAX_W * SNAPSHOT_MAX_H * 4

// Snapshot_Key names the pictured thing; 0 is no key.
Snapshot_Key :: distinct u64

// Snapshot_Uniforms matches composer_snapshot.wgsl.
Snapshot_Uniforms :: struct #align(16) {
	src_uv_pos:  [2]f32,
	src_uv_size: [2]f32,
	dst_size:    [2]f32,
	_:           [2]f32,
}
#assert(size_of(Snapshot_Uniforms) == 32)

Snapshot :: struct {
	key:      Snapshot_Key,
	texture:  contract.Gpu_Texture,
	view:     contract.Gpu_TextureView,
	uniforms: contract.Gpu_Buffer,
	width:    u32,
	height:   u32,
	stamp:    u64, // capture order; the lowest is the oldest
}

Snapshot_Store :: struct {
	device:      contract.Gpu_Device,
	queue:       contract.Gpu_Queue,
	format:      contract.Gpu_Format,
	shader:      contract.Gpu_ShaderModule,
	pipeline:    contract.Gpu_RenderPipeline,
	bind_layout: contract.Gpu_BindGroupLayout,
	sampler:     contract.Gpu_Sampler,
	items:       [SNAPSHOT_CAP]Snapshot,
	next_stamp:  u64,
	available:   bool,
}

// snapshot_store_init takes the format of the layers it will copy.
snapshot_store_init :: proc(
	s: ^Snapshot_Store,
	device: contract.Gpu_Device,
	queue: contract.Gpu_Queue,
	format: contract.Gpu_Format,
) -> bool {
	if s == nil || rawptr(device) == nil || rawptr(queue) == nil do return false
	s^ = {device = device, queue = queue, format = format, next_stamp = 1}

	s.sampler = contract.create_sampler(device)
	s.shader = contract.create_shader_module(device, SNAPSHOT_WGSL)
	if rawptr(s.sampler) != nil && rawptr(s.shader) != nil {
		s.pipeline = contract.create_render_pipeline(
			device, s.shader, "vs_main", s.shader, "fs_main", nil, format, .Opaque, .Triangle_List,
		)
	}
	if rawptr(s.pipeline) != nil do s.bind_layout = contract.pipeline_get_bind_group_layout(s.pipeline, 0)
	if rawptr(s.bind_layout) == nil {
		snapshot_store_destroy(s)
		return false
	}
	s.available = true
	return true
}

snapshot_store_destroy :: proc(s: ^Snapshot_Store) {
	if s == nil do return
	for &item in s.items do _item_free(&item)
	if rawptr(s.bind_layout) != nil do contract.destroy_bind_group_layout(s.bind_layout)
	if rawptr(s.pipeline) != nil do contract.destroy_render_pipeline(s.pipeline)
	if rawptr(s.shader) != nil do contract.destroy_shader_module(s.shader)
	if rawptr(s.sampler) != nil do contract.destroy_sampler(s.sampler)
	s^ = {}
}

// snapshot_fit scales w x h down, never up, into the largest snapshot size and keeps
// its shape. An empty source gives 0, 0.
snapshot_fit :: proc "contextless" (w, h: f32) -> (u32, u32) {
	if !(w >= 1 && h >= 1) do return 0, 0
	scale := min(1, SNAPSHOT_MAX_W / w, SNAPSHOT_MAX_H / h)
	return clamp(u32(w * scale + 0.5), 1, SNAPSHOT_MAX_W), clamp(u32(h * scale + 0.5), 1, SNAPSHOT_MAX_H)
}

// snapshot_capture encodes a copy of src's rect (in pixels) under key, replacing the
// key's older picture. The pixels are src's as of this point in enc. On failure the
// key has no picture: an outdated one is never left behind.
snapshot_capture :: proc(
	s: ^Snapshot_Store,
	enc: contract.Gpu_CommandEncoder,
	key: Snapshot_Key,
	src: ^composer.Composer_Layer,
	rect: composer.Composer_Rect,
) -> bool {
	if s == nil || !s.available || key == 0 do return false
	if rawptr(enc) == nil || src == nil || rawptr(src.view) == nil || src.width == 0 || src.height == 0 {
		snapshot_drop(s, key)
		return false
	}
	// A layer's width x height spans its whole texture, as the compositor's blit reads it.
	tex_w, tex_h := f32(src.width), f32(src.height)
	x0, y0 := clamp(rect.x, 0, tex_w), clamp(rect.y, 0, tex_h)
	x1, y1 := clamp(rect.x + rect.w, 0, tex_w), clamp(rect.y + rect.h, 0, tex_h)
	w, h := snapshot_fit(x1 - x0, y1 - y0)
	if w == 0 || h == 0 {
		snapshot_drop(s, key)
		return false
	}

	item := _item_for(s, key)
	if !_item_size(s, item, w, h) {
		_item_free(item)
		return false
	}
	uniforms := Snapshot_Uniforms{
		src_uv_pos  = {x0 / tex_w, y0 / tex_h},
		src_uv_size = {(x1 - x0) / tex_w, (y1 - y0) / tex_h},
		dst_size    = {f32(w), f32(h)},
	}
	contract.write_buffer(s.queue, item.uniforms, 0, &uniforms, size_of(uniforms))
	if !_encode(s, enc, item, src.view) {
		_item_free(item)
		return false
	}
	item.key = key
	item.stamp = s.next_stamp
	s.next_stamp += 1
	return true
}

// snapshot_get returns key's picture, or nil. The pointer holds until the next capture or drop.
snapshot_get :: proc(s: ^Snapshot_Store, key: Snapshot_Key) -> ^Snapshot {
	if s == nil || key == 0 do return nil
	for &item in s.items do if item.key == key do return &item
	return nil
}

snapshot_drop :: proc(s: ^Snapshot_Store, key: Snapshot_Key) {
	if item := snapshot_get(s, key); item != nil do _item_free(item)
}

// snapshot_bytes is the GPU memory the pictures use now.
snapshot_bytes :: proc(s: ^Snapshot_Store) -> (bytes: u64) {
	if s == nil do return 0
	for item in s.items do bytes += u64(item.width) * u64(item.height) * 4
	return bytes
}

// _item_for picks key's own item, else a free one, else the oldest.
@(private = "file")
_item_for :: proc(s: ^Snapshot_Store, key: Snapshot_Key) -> ^Snapshot {
	if own := snapshot_get(s, key); own != nil do return own
	oldest := &s.items[0]
	for &item in s.items {
		if item.key == 0 do return &item
		if item.stamp < oldest.stamp do oldest = &item
	}
	return oldest
}

// _item_size gives item a w x h texture, keeping the one it has when it already fits.
@(private = "file")
_item_size :: proc(s: ^Snapshot_Store, item: ^Snapshot, w, h: u32) -> bool {
	if rawptr(item.view) != nil && item.width == w && item.height == h do return true
	_item_free(item)
	usage := contract.Gpu_Texture_Usage.Render_Attach | contract.Gpu_Texture_Usage.Texture_Binding | contract.Gpu_Texture_Usage.Copy_Src
	item.texture = contract.create_texture(s.device, w, h, s.format, usage)
	if rawptr(item.texture) == nil do return false
	item.view = contract.create_texture_view(item.texture)
	item.uniforms = contract.create_buffer(
		s.device, size_of(Snapshot_Uniforms),
		contract.Gpu_Buffer_Usage.Uniform | contract.Gpu_Buffer_Usage.Copy_Dst, false,
	)
	item.width, item.height = w, h
	return rawptr(item.view) != nil && rawptr(item.uniforms) != nil
}

@(private = "file")
_item_free :: proc(item: ^Snapshot) {
	if rawptr(item.uniforms) != nil do contract.destroy_buffer(item.uniforms)
	if rawptr(item.view) != nil do contract.destroy_texture_view(item.view)
	if rawptr(item.texture) != nil do contract.destroy_texture(item.texture)
	item^ = {}
}

@(private = "file")
_encode :: proc(s: ^Snapshot_Store, enc: contract.Gpu_CommandEncoder, item: ^Snapshot, src: contract.Gpu_TextureView) -> bool {
	entries := [3]contract.Gpu_Bind_Entry{
		{binding = 0, buffer = item.uniforms, size = size_of(Snapshot_Uniforms), entry_type = .Buffer},
		{binding = 1, view = src, entry_type = .Texture_View},
		{binding = 2, sampler = s.sampler, entry_type = .Sampler},
	}
	// Per capture, not cached: captures are rare and the source view changes on resize.
	group := contract.create_bind_group(s.device, s.bind_layout, entries[:])
	if rawptr(group) == nil do return false
	defer contract.destroy_bind_group(group)

	pass := contract.begin_render_pass(enc, item.view, {0, 0, 0, 0}, .Clear)
	if rawptr(pass) == nil do return false
	contract.render_set_pipeline(pass, s.pipeline)
	contract.render_set_bind_group(pass, 0, group)
	contract.render_draw(pass, 3, 1)
	contract.end_render_pass(pass)
	return true
}
