package sprite

import "core:math"
import "core:mem"
import "core:testing"
import contract "../../backend"
import tc "../../../text/core"
import "../prim"

@(private = "file")
FONT_DIR :: #directory + "/../../../text/core/tests/fonts"
@(private = "file")
FONT_SANS :: FONT_DIR + "/NotoSans-Regular.ttf"
@(private = "file")
FONT_VAR :: FONT_DIR + "/Selawik-variable.ttf"
@(private = "file")
FONT_EMOJI :: FONT_DIR + "/NotoColorEmoji-subset.ttf"

@(private = "file")
HANDLE :: rawptr(uintptr(1))
@(private = "file")
DEVICE :: contract.Gpu_Device(HANDLE)
@(private = "file")
QUEUE :: contract.Gpu_Queue(HANDLE)
@(private = "file")
PASS :: contract.Gpu_RenderPassEncoder(HANDLE)

@(private = "file")
STYLE :: Text_Style{weight = .Regular, size_px = 16, density = 2}
@(private = "file")
WHITE :: prim.Color_Premul{1, 1, 1, 1}

@(private = "file")
Mock_Gpu :: struct {
	created:        int,
	destroyed:      int,
	region_uploads: int,
	buffer_writes:  int,
	draws:          int,
	blend_modes:    [4]contract.Gpu_Blend_Mode,
	blend_count:    int,
}

@(private = "file")
g_gpu: Mock_Gpu

@(private = "file")
_bind_null_backend :: proc() {
	g_gpu = {}
	contract.create_shader_module = proc(device: contract.Gpu_Device, source: string) -> contract.Gpu_ShaderModule {
		g_gpu.created += 1
		return contract.Gpu_ShaderModule(HANDLE)
	}
	contract.destroy_shader_module = proc(module: contract.Gpu_ShaderModule) {g_gpu.destroyed += 1}
	contract.create_render_pipeline = proc(
		device: contract.Gpu_Device,
		vs: contract.Gpu_ShaderModule,
		vs_entry: string,
		fs: contract.Gpu_ShaderModule,
		fs_entry: string,
		layouts: []contract.Gpu_Vertex_Layout,
		format: contract.Gpu_Format,
		blend: contract.Gpu_Blend_Mode,
		topology: contract.Gpu_Primitive_Topology,
	) -> contract.Gpu_RenderPipeline {
		g_gpu.created += 1
		if g_gpu.blend_count < len(g_gpu.blend_modes) {
			g_gpu.blend_modes[g_gpu.blend_count] = blend
			g_gpu.blend_count += 1
		}
		return contract.Gpu_RenderPipeline(HANDLE)
	}
	contract.destroy_render_pipeline = proc(pipeline: contract.Gpu_RenderPipeline) {g_gpu.destroyed += 1}
	contract.pipeline_get_bind_group_layout = proc(pipeline: contract.Gpu_RenderPipeline, index: u32) -> contract.Gpu_BindGroupLayout {
		g_gpu.created += 1
		return contract.Gpu_BindGroupLayout(HANDLE)
	}
	contract.destroy_bind_group_layout = proc(layout: contract.Gpu_BindGroupLayout) {g_gpu.destroyed += 1}
	contract.create_bind_group = proc(device: contract.Gpu_Device, layout: contract.Gpu_BindGroupLayout, entries: []contract.Gpu_Bind_Entry) -> contract.Gpu_BindGroup {
		g_gpu.created += 1
		return contract.Gpu_BindGroup(HANDLE)
	}
	contract.destroy_bind_group = proc(group: contract.Gpu_BindGroup) {g_gpu.destroyed += 1}
	contract.create_sampler = proc(device: contract.Gpu_Device) -> contract.Gpu_Sampler {
		g_gpu.created += 1
		return contract.Gpu_Sampler(HANDLE)
	}
	contract.destroy_sampler = proc(sampler: contract.Gpu_Sampler) {g_gpu.destroyed += 1}
	contract.create_buffer = proc(device: contract.Gpu_Device, size: u64, usage: contract.Gpu_Buffer_Usage, mapped: bool) -> contract.Gpu_Buffer {
		g_gpu.created += 1
		return contract.Gpu_Buffer(HANDLE)
	}
	contract.destroy_buffer = proc(buffer: contract.Gpu_Buffer) {g_gpu.destroyed += 1}
	contract.write_buffer = proc(queue: contract.Gpu_Queue, buffer: contract.Gpu_Buffer, offset: u64, data: rawptr, size: u64) {
		g_gpu.buffer_writes += 1
	}
	contract.create_texture = proc(device: contract.Gpu_Device, w, h: u32, format: contract.Gpu_Format, usage: contract.Gpu_Texture_Usage) -> contract.Gpu_Texture {
		g_gpu.created += 1
		return contract.Gpu_Texture(HANDLE)
	}
	contract.destroy_texture = proc(texture: contract.Gpu_Texture) {g_gpu.destroyed += 1}
	contract.create_texture_view = proc(texture: contract.Gpu_Texture) -> contract.Gpu_TextureView {
		g_gpu.created += 1
		return contract.Gpu_TextureView(HANDLE)
	}
	contract.destroy_texture_view = proc(view: contract.Gpu_TextureView) {g_gpu.destroyed += 1}
	contract.write_texture_region = proc(queue: contract.Gpu_Queue, texture: contract.Gpu_Texture, x, y, w, h, bytes_per_row: u32, data: []u8) {
		g_gpu.region_uploads += 1
	}
	contract.render_set_pipeline = proc(pass: contract.Gpu_RenderPassEncoder, pipeline: contract.Gpu_RenderPipeline) {}
	contract.render_set_bind_group = proc(pass: contract.Gpu_RenderPassEncoder, index: u32, group: contract.Gpu_BindGroup) {}
	contract.render_draw_range = proc(pass: contract.Gpu_RenderPassEncoder, vertex_count, instance_count, first_vertex, first_instance: u32) {
		g_gpu.draws += 1
	}
}

@(test)
test_shelf_packer_pack_and_reset :: proc(t: ^testing.T) {
	p: Shelf_Packer
	_packer_reset(&p, 64)

	x0, y0, ok0 := _packer_place(&p, 30, 20)
	testing.expect(t, ok0)
	testing.expect_value(t, x0, 0)
	testing.expect_value(t, y0, 0)

	x1, y1, ok1 := _packer_place(&p, 30, 18)
	testing.expect(t, ok1)
	testing.expect_value(t, x1, 30)
	testing.expect_value(t, y1, 0)

	// Next 30x20 opens a second shelf at y=20.
	x2, y2, ok2 := _packer_place(&p, 30, 20)
	testing.expect(t, ok2)
	testing.expect_value(t, x2, 0)
	testing.expect_value(t, y2, 20)

	// Too large for remaining height fails cleanly.
	_, _, ok3 := _packer_place(&p, 64, 30)
	testing.expect(t, !ok3)

	// Reset restores the exact starting coordinates.
	_packer_reset(&p, 64)
	xr, yr, okr := _packer_place(&p, 30, 20)
	testing.expect(t, okr)
	testing.expect_value(t, xr, 0)
	testing.expect_value(t, yr, 0)
}

@(test)
test_shaper_weights_and_cache_zero_alloc :: proc(t: ^testing.T) {
	// Variable font provides .Variation for Bold without a separate file.
	var_shaper: Text_Shaper
	fonts_var := Font_Set{
		weights = #partial {.Regular = {path = FONT_VAR}},
	}
	testing.expect_value(t, text_shaper_init(&var_shaper, fonts_var), tc.Error.None)
	defer text_shaper_destroy(&var_shaper)
	testing.expect_value(t, text_weight_source(&var_shaper, .Regular), Weight_Source.File)
	testing.expect_value(t, text_weight_source(&var_shaper, .Bold), Weight_Source.Variation)

	// Static font falls back to Regular (never synthetic bold).
	shaper: Text_Shaper
	fonts := Font_Set{
		weights = #partial {.Regular = {path = FONT_SANS}},
	}
	testing.expect_value(t, text_shaper_init(&shaper, fonts), tc.Error.None)
	defer text_shaper_destroy(&shaper)
	testing.expect_value(t, text_weight_source(&shaper, .Bold), Weight_Source.Regular_Fallback)

	// Warm the cache with one call.
	sz1, err1 := text_measure(&shaper, "Hello Term", STYLE)
	testing.expect_value(t, err1, tc.Error.None)
	testing.expect(t, sz1.x > 0 && sz1.y > 0)
	testing.expect_value(t, shaper.stats.misses, u64(1))

	// Steady-state cache hit must allocate 0 bytes.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	{
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = mem.tracking_allocator(&track)
		sz2, err2 := text_measure(&shaper, "Hello Term", STYLE)
		testing.expect_value(t, err2, tc.Error.None)
		testing.expect_value(t, sz2, sz1)

		carets: [32]f32
		n, cerr := text_carets(&shaper, "Hello Term", STYLE, carets[:])
		testing.expect_value(t, cerr, tc.Error.None)
		testing.expect_value(t, n, 11)
		testing.expect_value(t, carets[0], f32(0))
		testing.expect(t, abs(carets[n - 1] - sz1.x) < 0.01)
	}
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, shaper.stats.hits, u64(2))

	// Too-short caret buffer reports .Capacity with required length.
	short_carets: [2]f32
	need, cap_err := text_carets(&shaper, "Hello Term", STYLE, short_carets[:])
	testing.expect_value(t, cap_err, tc.Error.Capacity)
	testing.expect_value(t, need, 11)

	// Hash collision safety: identical Run_Key with different text must not return wrong run.
	forced_key := Run_Key{
		text_hash    = 0x12345678,
		size_bits    = transmute(u32)STYLE.size_px,
		density_bits = transmute(u32)STYLE.density,
		weight       = STYLE.weight,
	}
	r_a, ea := _shape_keyed(&shaper, "AAA", STYLE, forced_key)
	testing.expect_value(t, ea, tc.Error.None)
	r_b, eb := _shape_keyed(&shaper, "WWWWWW", STYLE, forced_key)
	testing.expect_value(t, eb, tc.Error.None)
	testing.expect(t, r_b.width > r_a.width)
}

@(test)
test_sprite_pipeline_mono_color_zero_alloc_and_errors :: proc(t: ^testing.T) {
	_bind_null_backend()

	shaper: Text_Shaper
	fallbacks := [?]Font_Source{{path = FONT_EMOJI}}
	fonts := Font_Set{
		weights   = #partial {.Regular = {path = FONT_SANS}},
		fallbacks = fallbacks[:],
	}
	testing.expect_value(t, text_shaper_init(&shaper, fonts), tc.Error.None)
	defer text_shaper_destroy(&shaper)

	pipe: Sprite_Pipeline
	testing.expect_value(t, sprite_init(&pipe, &shaper, DEVICE, QUEUE, .BGRA8_Unorm), Sprite_Init_Error.None)
	defer {
		sprite_destroy(&pipe)
		testing.expect_value(t, g_gpu.created, g_gpu.destroyed)
	}

	// Both mono and color pipelines must use .Premultiplied.
	testing.expect_value(t, g_gpu.blend_count, 2)
	testing.expect_value(t, g_gpu.blend_modes[0], contract.Gpu_Blend_Mode.Premultiplied)
	testing.expect_value(t, g_gpu.blend_modes[1], contract.Gpu_Blend_Mode.Premultiplied)

	// Warm-up frame: mono text + color emoji (U+1F600).
	testing.expect_value(t, sprite_begin(&pipe, 800, 600), prim.Push_Error.None)
	r_warm, err_warm := sprite_push_text(&pipe, "Hi 😀", STYLE, {10, 40}, WHITE)
	testing.expect_value(t, err_warm, prim.Push_Error.None)
	testing.expect(t, r_warm.count[.Mono] >= 2)
	testing.expect(t, r_warm.count[.Color] >= 1)
	testing.expect(t, g_gpu.region_uploads >= 3)
	sprite_flush(&pipe)
	sprite_draw(&pipe, PASS, r_warm)
	testing.expect_value(t, g_gpu.draws, 2)

	// Steady-state frame: 0 allocations, 0 new atlas uploads.
	uploads_before := g_gpu.region_uploads
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	{
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = mem.tracking_allocator(&track)
		testing.expect_value(t, sprite_begin(&pipe, 800, 600), prim.Push_Error.None)
		r_steady, err_steady := sprite_push_text(&pipe, "Hi 😀", STYLE, {10, 40}, WHITE)
		testing.expect_value(t, err_steady, prim.Push_Error.None)
		sprite_flush(&pipe)
		sprite_draw(&pipe, PASS, r_steady)
	}
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, g_gpu.region_uploads, uploads_before)

	// Invalid args (NaN) rejected cleanly without appending.
	nan := math.nan_f32()
	_, err_nan := sprite_push_text(&pipe, "a", STYLE, {nan, 0}, WHITE)
	testing.expect_value(t, err_nan, prim.Push_Error.Invalid_Args)
}

// The offsets WGSL gives struct Sprite in sprite.wgsl: vec4 aligns to 16, vec2 to 8, f32 to 4.
@(test)
test_sprite_instance_layout :: proc(t: ^testing.T) {
	testing.expect_value(t, size_of(Sprite_Instance), 80)
	testing.expect_value(t, align_of(Sprite_Instance), 16)
	testing.expect_value(t, offset_of(Sprite_Instance, rect), uintptr(0))
	testing.expect_value(t, offset_of(Sprite_Instance, uv), uintptr(16))
	testing.expect_value(t, offset_of(Sprite_Instance, color), uintptr(32))
	testing.expect_value(t, offset_of(Sprite_Instance, clip_rect), uintptr(48))
	testing.expect_value(t, offset_of(Sprite_Instance, clip_radius), uintptr(64))
	testing.expect_value(t, offset_of(Sprite_Instance, rotation), uintptr(68))
	testing.expect_value(t, offset_of(Sprite_Instance, pivot), uintptr(72))
}

@(test)
test_sprite_rotation :: proc(t: ^testing.T) {
	_bind_null_backend()

	shaper: Text_Shaper
	fallbacks := [?]Font_Source{{path = FONT_EMOJI}}
	fonts := Font_Set{
		weights   = #partial {.Regular = {path = FONT_SANS}},
		fallbacks = fallbacks[:],
	}
	testing.expect_value(t, text_shaper_init(&shaper, fonts), tc.Error.None)
	defer text_shaper_destroy(&shaper)

	pipe: Sprite_Pipeline
	testing.expect_value(t, sprite_init(&pipe, &shaper, DEVICE, QUEUE, .BGRA8_Unorm), Sprite_Init_Error.None)
	defer sprite_destroy(&pipe)
	testing.expect_value(t, sprite_begin(&pipe, 800, 600), prim.Push_Error.None)

	TEXT :: "Hi 😀"
	POS :: [2]f32{10, 40}
	CLIP :: prim.Clip{rect = {0, 0, 200, 100}, radius = 4}
	ANGLE :: f32(-0.75)
	PIVOT :: [2]f32{-12.5, 40.25} // a pivot may lie off the screen

	plain, plain_err := sprite_push_text(&pipe, TEXT, STYLE, POS, WHITE, CLIP)
	testing.expect_value(t, plain_err, prim.Push_Error.None)
	turned, turned_err := sprite_push_text(&pipe, TEXT, STYLE, POS, WHITE, CLIP, ANGLE, PIVOT)
	testing.expect_value(t, turned_err, prim.Push_Error.None)

	// Mono and colour glyphs alike carry the rotation; everything else is as without one.
	for &b, kind in pipe.batches {
		testing.expect(t, plain.count[kind] > 0)
		testing.expect_value(t, turned.count[kind], plain.count[kind])
		for i in 0 ..< min(plain.count[kind], turned.count[kind]) {
			want := b.instances[plain.first[kind] + i]
			testing.expect_value(t, want.rotation, f32(0))
			testing.expect_value(t, want.pivot, [2]f32{})
			want.rotation = ANGLE
			want.pivot = PIVOT
			testing.expect_value(t, b.instances[turned.first[kind] + i], want)
		}
	}

	// A value that is not finite is refused and appends nothing.
	before := [Atlas_Kind]int{.Mono = pipe.batches[.Mono].count, .Color = pipe.batches[.Color].count}
	bad := [?]f32{math.nan_f32(), math.inf_f32(1), math.inf_f32(-1)}
	for v in bad {
		cases := [?][3]f32{{v, 0, 0}, {1, v, 0}, {1, 0, v}, {0, v, 0}} // rotation, pivot x, pivot y
		for c in cases {
			range, err := sprite_push_text(&pipe, TEXT, STYLE, POS, WHITE, CLIP, c[0], {c[1], c[2]})
			testing.expect_value(t, err, prim.Push_Error.Invalid_Args)
			testing.expect_value(t, range, Sprite_Range{})
		}
	}
	for &b, kind in pipe.batches do testing.expect_value(t, b.count, before[kind])
}

@(test)
test_sprite_overflow_and_atlas_reset ::proc(t: ^testing.T) {
	_bind_null_backend()

	shaper: Text_Shaper
	fonts := Font_Set{weights = #partial {.Regular = {path = FONT_SANS}}}
	testing.expect_value(t, text_shaper_init(&shaper, fonts), tc.Error.None)
	defer text_shaper_destroy(&shaper)

	// Small instance cap: pushing more glyphs than max_mono fails atomically with .Full.
	pipe: Sprite_Pipeline
	testing.expect_value(t, sprite_init(&pipe, &shaper, DEVICE, QUEUE, .BGRA8_Unorm, {max_mono = 3}), Sprite_Init_Error.None)
	defer sprite_destroy(&pipe)

	testing.expect_value(t, sprite_begin(&pipe, 800, 600), prim.Push_Error.None)
	_, err_full := sprite_push_text(&pipe, "ABCD", STYLE, {0, 20}, WHITE)
	testing.expect_value(t, err_full, prim.Push_Error.Full)
	testing.expect_value(t, pipe.batches[.Mono].count, 0)

	// Small atlas cap: fills mid-frame -> returns .Full and marks reset_pending; next sprite_begin resets.
	pipe2: Sprite_Pipeline
	testing.expect_value(t, sprite_init(&pipe2, &shaper, DEVICE, QUEUE, .BGRA8_Unorm, {max_glyphs = 4}), Sprite_Init_Error.None)
	defer sprite_destroy(&pipe2)

	testing.expect_value(t, sprite_begin(&pipe2, 800, 600), prim.Push_Error.None)
	_, e1 := sprite_push_text(&pipe2, "ABCD", STYLE, {0, 20}, WHITE)
	testing.expect_value(t, e1, prim.Push_Error.None)
	_, e2 := sprite_push_text(&pipe2, "EF", STYLE, {0, 40}, WHITE)
	testing.expect_value(t, e2, prim.Push_Error.Full)
	testing.expect(t, pipe2.batches[.Mono].reset_pending)

	// Next frame resets the atlas and accepts "EF".
	testing.expect_value(t, sprite_begin(&pipe2, 800, 600), prim.Push_Error.None)
	testing.expect_value(t, pipe2.batches[.Mono].atlas.resets, u64(1))
	r3, e3 := sprite_push_text(&pipe2, "EF", STYLE, {0, 40}, WHITE)
	testing.expect_value(t, e3, prim.Push_Error.None)
	testing.expect_value(t, r3.count[.Mono], u32(2))
}
