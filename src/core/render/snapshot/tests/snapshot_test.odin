package snapshot_tests

// Snapshot store: sizes, the memory ceiling, replacement order and failure paths.
// The pixels are checked on a real GPU by harness_render_terminal --test.

import "core:testing"

import snapshot "../"
import contract "../../../../../packages/composer/backend"
import composer "../../../../../packages/composer"

@(private = "file")
_s_live_textures, _s_live_buffers, _s_passes: int
@(private = "file")
_s_next: uintptr
@(private = "file")
_s_fail_texture, _s_fail_group: bool
@(private = "file")
_s_uniforms: snapshot.Snapshot_Uniforms

@(private = "file")
_S_HANDLE :: rawptr(uintptr(0xA000))

@(private = "file")
_s_create_texture :: proc(device: contract.Gpu_Device, width, height: u32, format: contract.Gpu_Format, usage: contract.Gpu_Texture_Usage) -> contract.Gpu_Texture {
	if _s_fail_texture do return nil
	_s_live_textures += 1
	_s_next += 1
	return contract.Gpu_Texture(rawptr(_s_next))
}

@(private = "file")
_s_destroy_texture :: proc(texture: contract.Gpu_Texture) {
	_s_live_textures -= 1
}

@(private = "file")
_s_create_buffer :: proc(device: contract.Gpu_Device, size: u64, usage: contract.Gpu_Buffer_Usage, mapped_at_creation: bool) -> contract.Gpu_Buffer {
	_s_live_buffers += 1
	return contract.Gpu_Buffer(_S_HANDLE)
}

@(private = "file")
_s_destroy_buffer :: proc(buffer: contract.Gpu_Buffer) {
	_s_live_buffers -= 1
}

@(private = "file")
_s_write_buffer :: proc(queue: contract.Gpu_Queue, buffer: contract.Gpu_Buffer, offset: u64, data: rawptr, size: u64) {
	_s_uniforms = (^snapshot.Snapshot_Uniforms)(data)^
}

@(private = "file")
_s_create_group :: proc(device: contract.Gpu_Device, l: contract.Gpu_BindGroupLayout, entries: []contract.Gpu_Bind_Entry) -> contract.Gpu_BindGroup {
	return nil if _s_fail_group else contract.Gpu_BindGroup(_S_HANDLE)
}

@(private = "file")
_s_begin_pass :: proc(encoder: contract.Gpu_CommandEncoder, color_view: contract.Gpu_TextureView, clear_color: [4]f64, load_op: contract.Gpu_Load_Op) -> contract.Gpu_RenderPassEncoder {
	_s_passes += 1
	return contract.Gpu_RenderPassEncoder(_S_HANDLE)
}

@(private = "file")
_s_create_pipeline :: proc(
	device: contract.Gpu_Device,
	vertex_shader: contract.Gpu_ShaderModule,
	vertex_entry: string,
	fragment_shader: contract.Gpu_ShaderModule,
	fragment_entry: string,
	vertex_layouts: []contract.Gpu_Vertex_Layout,
	format: contract.Gpu_Format,
	blend: contract.Gpu_Blend_Mode,
	topology: contract.Gpu_Primitive_Topology,
) -> contract.Gpu_RenderPipeline {
	return contract.Gpu_RenderPipeline(_S_HANDLE)
}

@(private = "file")
_s_setup :: proc(t: ^testing.T, s: ^snapshot.Snapshot_Store) {
	contract.create_sampler = proc(device: contract.Gpu_Device) -> contract.Gpu_Sampler {
		return contract.Gpu_Sampler(_S_HANDLE)
	}
	contract.destroy_sampler = proc(sampler: contract.Gpu_Sampler) {}
	contract.create_shader_module = proc(device: contract.Gpu_Device, source: string) -> contract.Gpu_ShaderModule {
		return contract.Gpu_ShaderModule(_S_HANDLE)
	}
	contract.destroy_shader_module = proc(module: contract.Gpu_ShaderModule) {}
	contract.create_render_pipeline = _s_create_pipeline
	contract.destroy_render_pipeline = proc(p: contract.Gpu_RenderPipeline) {}
	contract.pipeline_get_bind_group_layout = proc(p: contract.Gpu_RenderPipeline, index: u32) -> contract.Gpu_BindGroupLayout {
		return contract.Gpu_BindGroupLayout(_S_HANDLE)
	}
	contract.destroy_bind_group_layout = proc(l: contract.Gpu_BindGroupLayout) {}
	contract.create_texture_view = proc(texture: contract.Gpu_Texture) -> contract.Gpu_TextureView {
		return contract.Gpu_TextureView(_S_HANDLE)
	}
	contract.destroy_texture_view = proc(view: contract.Gpu_TextureView) {}
	contract.destroy_bind_group = proc(group: contract.Gpu_BindGroup) {}
	contract.end_render_pass = proc(pass: contract.Gpu_RenderPassEncoder) {}
	contract.render_set_pipeline = proc(pass: contract.Gpu_RenderPassEncoder, p: contract.Gpu_RenderPipeline) {}
	contract.render_set_bind_group = proc(pass: contract.Gpu_RenderPassEncoder, index: u32, group: contract.Gpu_BindGroup) {}
	contract.render_draw = proc(pass: contract.Gpu_RenderPassEncoder, vertices, instances: u32) {}
	contract.create_texture = _s_create_texture
	contract.destroy_texture = _s_destroy_texture
	contract.create_buffer = _s_create_buffer
	contract.destroy_buffer = _s_destroy_buffer
	contract.write_buffer = _s_write_buffer
	contract.create_bind_group = _s_create_group
	contract.begin_render_pass = _s_begin_pass
	_s_live_textures, _s_live_buffers, _s_passes = 0, 0, 0
	_s_next = 0x4000
	_s_fail_texture, _s_fail_group = false, false
	testing.expect(t, snapshot.snapshot_store_init(s, contract.Gpu_Device(_S_HANDLE), contract.Gpu_Queue(_S_HANDLE), .BGRA8_Unorm))
}

@(private = "file")
_s_layer :: proc(w, h: u32) -> composer.Composer_Layer {
	return {view = contract.Gpu_TextureView(_S_HANDLE), width = w, height = h, cap_width = w, cap_height = h}
}

@(private = "file")
_S_ENC :: contract.Gpu_CommandEncoder(_S_HANDLE)

@test
test_snapshot_fit_keeps_shape_and_never_scales_up :: proc(t: ^testing.T) {
	cases := [?]struct{ w, h: f32, want_w, want_h: u32 }{
		{2560, 1600, 640, 400},
		{1000, 2000, 240, 480}, // tall: the height limits
		{300, 200, 300, 200},
		{100000, 10, 640, 1}, // a very flat source keeps at least one row
		{0, 100, 0, 0},
		{100, -5, 0, 0},
	}
	for c in cases {
		w, h := snapshot.snapshot_fit(c.w, c.h)
		testing.expectf(t, w == c.want_w && h == c.want_h, "%vx%v -> %vx%v, want %vx%v", c.w, c.h, w, h, c.want_w, c.want_h)
	}
}

@test
test_snapshot_capture_reads_the_rect_and_reuses_the_texture :: proc(t: ^testing.T) {
	s: snapshot.Snapshot_Store
	_s_setup(t, &s)
	src := _s_layer(2560, 2048)

	testing.expect(t, snapshot.snapshot_capture(&s, _S_ENC, 7, &src, {0, 512, 2560, 1024}))
	testing.expect_value(t, _s_uniforms.src_uv_pos, [2]f32{0, 0.25})
	testing.expect_value(t, _s_uniforms.src_uv_size, [2]f32{1, 0.5})
	testing.expect_value(t, _s_uniforms.dst_size, [2]f32{640, 256})
	tex := snapshot.snapshot_get(&s, 7).texture

	testing.expect(t, snapshot.snapshot_capture(&s, _S_ENC, 7, &src, {0, 512, 2560, 1024}))
	testing.expect(t, snapshot.snapshot_get(&s, 7).texture == tex, "same size keeps the texture")

	// A rect that sticks out is cut to the layer; the new shape needs a new texture.
	testing.expect(t, snapshot.snapshot_capture(&s, _S_ENC, 7, &src, {-100, 1024, 9999, 9999}))
	testing.expect_value(t, _s_uniforms.src_uv_pos, [2]f32{0, 0.5})
	testing.expect_value(t, _s_uniforms.src_uv_size, [2]f32{1, 0.5})
	testing.expect_value(t, _s_live_textures, 1)
	testing.expect_value(t, _s_passes, 3)

	snapshot.snapshot_store_destroy(&s)
	testing.expect_value(t, _s_live_textures, 0)
	testing.expect_value(t, _s_live_buffers, 0)
}

@test
test_snapshot_store_is_bounded_and_replaces_the_oldest :: proc(t: ^testing.T) {
	s: snapshot.Snapshot_Store
	_s_setup(t, &s)
	src := _s_layer(2560, 1920)
	full := composer.rect_make(0, 0, 2560, 1920)

	for i in 1 ..= snapshot.SNAPSHOT_CAP {
		testing.expect(t, snapshot.snapshot_capture(&s, _S_ENC, snapshot.Snapshot_Key(i), &src, full))
	}
	testing.expect_value(t, snapshot.snapshot_bytes(&s), u64(snapshot.SNAPSHOT_MAX_BYTES))

	// 1 is captured again, so 2 is now the oldest.
	testing.expect(t, snapshot.snapshot_capture(&s, _S_ENC, 1, &src, full))
	testing.expect(t, snapshot.snapshot_capture(&s, _S_ENC, 1000, &src, full))
	testing.expect(t, snapshot.snapshot_get(&s, 1) != nil && snapshot.snapshot_get(&s, 1000) != nil)
	testing.expect(t, snapshot.snapshot_get(&s, 2) == nil, "the oldest makes room")
	testing.expect_value(t, _s_live_textures, snapshot.SNAPSHOT_CAP)

	// A dropped picture's place is used before any picture is replaced.
	snapshot.snapshot_drop(&s, 5)
	testing.expect_value(t, _s_live_textures, snapshot.SNAPSHOT_CAP - 1)
	testing.expect(t, snapshot.snapshot_capture(&s, _S_ENC, 1001, &src, full))
	testing.expect(t, snapshot.snapshot_get(&s, 3) != nil)
	snapshot.snapshot_store_destroy(&s)
}

@test
test_snapshot_failure_leaves_no_outdated_picture :: proc(t: ^testing.T) {
	s: snapshot.Snapshot_Store
	_s_setup(t, &s)
	src := _s_layer(800, 600)
	full := composer.rect_make(0, 0, 800, 600)

	testing.expect(t, !snapshot.snapshot_capture(&s, _S_ENC, 0, &src, full), "0 is no key")

	testing.expect(t, snapshot.snapshot_capture(&s, _S_ENC, 1, &src, full))
	testing.expect(t, !snapshot.snapshot_capture(&s, _S_ENC, 1, &src, {900, 0, 100, 100}), "rect outside the layer")
	testing.expect(t, snapshot.snapshot_get(&s, 1) == nil)

	testing.expect(t, snapshot.snapshot_capture(&s, _S_ENC, 1, &src, full))
	_s_fail_group = true
	testing.expect(t, !snapshot.snapshot_capture(&s, _S_ENC, 1, &src, full))
	testing.expect(t, snapshot.snapshot_get(&s, 1) == nil)
	_s_fail_group = false

	_s_fail_texture = true
	testing.expect(t, !snapshot.snapshot_capture(&s, _S_ENC, 2, &src, full))
	testing.expect(t, snapshot.snapshot_get(&s, 2) == nil)
	testing.expect_value(t, _s_live_textures, 0)
	testing.expect_value(t, _s_live_buffers, 0)
	snapshot.snapshot_store_destroy(&s)
	testing.expect(t, !snapshot.snapshot_capture(&s, _S_ENC, 1, &src, full), "a destroyed store takes nothing")
}
