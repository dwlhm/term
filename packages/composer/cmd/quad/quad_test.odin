package quad

import contract "../../backend"
import "../prim"
import "core:math"
import "core:mem"
import "core:strings"
import "core:testing"

// ----------------------------------------------------------------------------
// Null backend: hands out fake handles, counts live objects, records calls.
// The backend's procs are globals, so these tests need ODIN_TEST_THREADS=1.
// ----------------------------------------------------------------------------

@(private = "file")
Create_Step :: enum {
	None,
	Shader_Module,
	Pipeline,
	Bind_Layout,
	Buffer,
	Bind_Group,
}

@(private = "file")
Null_Backend :: struct {
	fail_at:        Create_Step,
	next_handle:    uintptr,
	live:           [Create_Step]int,
	blend:          contract.Gpu_Blend_Mode,
	topology:       contract.Gpu_Primitive_Topology,
	entries_found:  bool,
	vertex_layouts: int,
	buffer_size:    u64,
	buffer_usage:   contract.Gpu_Buffer_Usage,
	bound_size:     u64,
	writes:         int,
	write_size:     u64,
	write_first:    Quad_Instance,
	draws:          int,
	draw_args:      [4]u32,
}

@(private = "file")
_null: Null_Backend

@(private = "file")
_create :: proc(step: Create_Step) -> rawptr {
	if _null.fail_at == step do return nil
	_null.live[step] += 1
	_null.next_handle += 1
	return rawptr(_null.next_handle)
}

@(private = "file")
_install_null_backend :: proc(fail_at := Create_Step.None) {
	_null = {fail_at = fail_at}

	contract.create_shader_module = proc(_: contract.Gpu_Device, _: string) -> contract.Gpu_ShaderModule {
		return contract.Gpu_ShaderModule(_create(.Shader_Module))
	}
	contract.destroy_shader_module = proc(_: contract.Gpu_ShaderModule) {_null.live[.Shader_Module] -= 1}
	contract.create_render_pipeline = proc(
		_: contract.Gpu_Device,
		_: contract.Gpu_ShaderModule,
		vertex_entry: string,
		_: contract.Gpu_ShaderModule,
		fragment_entry: string,
		vertex_layouts: []contract.Gpu_Vertex_Layout,
		_: contract.Gpu_Format,
		blend: contract.Gpu_Blend_Mode,
		topology: contract.Gpu_Primitive_Topology,
	) -> contract.Gpu_RenderPipeline {
		source := string(QUAD_WGSL)
		_null.entries_found = strings.contains(source, vertex_entry) && strings.contains(source, fragment_entry)
		_null.vertex_layouts = len(vertex_layouts)
		_null.blend = blend
		_null.topology = topology
		return contract.Gpu_RenderPipeline(_create(.Pipeline))
	}
	contract.destroy_render_pipeline = proc(_: contract.Gpu_RenderPipeline) {_null.live[.Pipeline] -= 1}
	contract.pipeline_get_bind_group_layout = proc(_: contract.Gpu_RenderPipeline, _: u32) -> contract.Gpu_BindGroupLayout {
		return contract.Gpu_BindGroupLayout(_create(.Bind_Layout))
	}
	contract.destroy_bind_group_layout = proc(_: contract.Gpu_BindGroupLayout) {_null.live[.Bind_Layout] -= 1}
	contract.create_buffer = proc(_: contract.Gpu_Device, size: u64, usage: contract.Gpu_Buffer_Usage, _: bool) -> contract.Gpu_Buffer {
		_null.buffer_size = size
		_null.buffer_usage = usage
		return contract.Gpu_Buffer(_create(.Buffer))
	}
	contract.destroy_buffer = proc(_: contract.Gpu_Buffer) {_null.live[.Buffer] -= 1}
	contract.create_bind_group = proc(
		_: contract.Gpu_Device,
		_: contract.Gpu_BindGroupLayout,
		entries: []contract.Gpu_Bind_Entry,
	) -> contract.Gpu_BindGroup {
		if len(entries) == 1 do _null.bound_size = entries[0].size
		return contract.Gpu_BindGroup(_create(.Bind_Group))
	}
	contract.destroy_bind_group = proc(_: contract.Gpu_BindGroup) {_null.live[.Bind_Group] -= 1}
	contract.write_buffer = proc(_: contract.Gpu_Queue, _: contract.Gpu_Buffer, _: u64, data: rawptr, size: u64) {
		_null.writes += 1
		_null.write_size = size
		_null.write_first = (^Quad_Instance)(data)^
	}
	contract.render_set_pipeline = proc(_: contract.Gpu_RenderPassEncoder, _: contract.Gpu_RenderPipeline) {}
	contract.render_set_bind_group = proc(_: contract.Gpu_RenderPassEncoder, _: u32, _: contract.Gpu_BindGroup) {}
	contract.render_draw_range = proc(_: contract.Gpu_RenderPassEncoder, vertex_count, instance_count, first_vertex, first_instance: u32) {
		_null.draws += 1
		_null.draw_args = {vertex_count, instance_count, first_vertex, first_instance}
	}
}

@(private = "file")
FAKE_DEVICE := contract.Gpu_Device(uintptr(0xD0))
@(private = "file")
FAKE_QUEUE := contract.Gpu_Queue(uintptr(0xD1))
@(private = "file")
FAKE_PASS := contract.Gpu_RenderPassEncoder(uintptr(0xD2))

@(private = "file")
_new_pipeline :: proc(t: ^testing.T) -> ^Quad_Pipeline {
	_install_null_backend()
	p := new(Quad_Pipeline)
	testing.expect(t, quad_pipeline_init(p, FAKE_DEVICE, FAKE_QUEUE, .BGRA8_Unorm), "init on the null backend")
	return p
}

@(private = "file")
_free_pipeline :: proc(p: ^Quad_Pipeline) {
	quad_pipeline_destroy(p)
	free(p)
}

@(private = "file")
_sample :: proc() -> Quad_Instance {
	return {
		rect          = {10, 20, 100, 50},
		radii         = {1, 2, 3, 4},
		fill          = prim.color_premul_from_rgba8(200, 100, 50, 128),
		border_color  = prim.color_premul_from_rgba8(255, 255, 255, 255),
		clip          = {rect = {0, 0, 60, 60}, radius = 8},
		border_width  = 2,
		screen_size   = {800, 600},
		top_highlight = prim.color_premul_from_rgba8(255, 255, 255, 26),
		bottom_shade  = prim.color_premul_from_rgba8(0, 0, 0, 89),
	}
}

// ----------------------------------------------------------------------------
// Tests
// ----------------------------------------------------------------------------

@(test)
test_instance_matches_wgsl_layout :: proc(t: ^testing.T) {
	// The storage array's stride is the struct size rounded up to vec4's 16 bytes.
	testing.expect_value(t, size_of(Quad_Instance), 176)
	testing.expect_value(t, align_of(Quad_Instance), 16)
	testing.expect_value(t, offset_of(Quad_Instance, gradient_mode), 140)
	testing.expect_value(t, offset_of(Quad_Instance, fill_end), 144)
	testing.expect_value(t, offset_of(Quad_Instance, border_dash), 160)

	// As floats, in the member order of quad.wgsl.
	q := Quad_Instance {
		rect          = {0, 1, 2, 3},
		radii         = {4, 5, 6, 7},
		fill          = {8, 9, 10, 11},
		border_color  = {12, 13, 14, 15},
		clip          = {rect = {16, 17, 18, 19}, radius = 20},
		border_width  = 21,
		screen_size   = {22, 23},
		top_highlight = {24, 25, 26, 27},
		bottom_shade  = {28, 29, 30, 31},
		pivot         = {32, 33},
		rotation      = 34,
		gradient_mode = transmute(u32)f32(35), // the one member that is no float
		fill_end      = {36, 37, 38, 39},
		border_dash   = {40, 41},
		_pad          = {42, 43},
	}
	for v, i in transmute([44]f32)q do testing.expect_value(t, v, f32(i))
}

@(test)
test_init_creates_and_destroy_releases_everything :: proc(t: ^testing.T) {
	p := _new_pipeline(t)
	defer free(p)

	testing.expect(t, p.available)
	testing.expect_value(t, _null.blend, contract.Gpu_Blend_Mode.Premultiplied)
	testing.expect_value(t, _null.topology, contract.Gpu_Primitive_Topology.Triangle_List)
	testing.expect_value(t, _null.vertex_layouts, 0)
	testing.expect(t, _null.entries_found, "the shader has both entry points")
	testing.expect_value(t, _null.buffer_size, u64(DEFAULT_MAX_QUAD_INSTANCES * size_of(Quad_Instance)))
	testing.expect_value(t, _null.bound_size, _null.buffer_size)
	testing.expect_value(t, _null.buffer_usage, contract.Gpu_Buffer_Usage.Storage | contract.Gpu_Buffer_Usage.Copy_Dst)
	for step in Create_Step do testing.expect_value(t, _null.live[step], 0 if step == .None else 1)

	quad_pipeline_destroy(p)
	quad_pipeline_destroy(p) // a second destroy must release nothing twice
	testing.expect(t, !p.available)
	for n in _null.live do testing.expect_value(t, n, 0)
	testing.expect_value(t, quad_push(p, _sample()), prim.Push_Error.Backend_Unavailable)
}

@(test)
test_init_failure_releases_what_was_created :: proc(t: ^testing.T) {
	p := new(Quad_Pipeline)
	defer free(p)
	for step in Create_Step {
		if step == .None do continue
		_install_null_backend(step)
		testing.expectf(t, !quad_pipeline_init(p, FAKE_DEVICE, FAKE_QUEUE, .BGRA8_Unorm), "init must fail at %v", step)
		testing.expectf(t, !p.available, "available after failing at %v", step)
		for n, kind in _null.live do testing.expectf(t, n == 0, "failing at %v leaks %v", step, kind)
	}
}

@(test)
test_init_rejects_bad_arguments :: proc(t: ^testing.T) {
	_install_null_backend()
	p := new(Quad_Pipeline)
	defer free(p)
	testing.expect(t, !quad_pipeline_init(nil, FAKE_DEVICE, FAKE_QUEUE, .BGRA8_Unorm))
	testing.expect(t, !quad_pipeline_init(p, nil, FAKE_QUEUE, .BGRA8_Unorm))
	testing.expect(t, !quad_pipeline_init(p, FAKE_DEVICE, nil, .BGRA8_Unorm))
	testing.expect(t, !quad_pipeline_init(p, FAKE_DEVICE, FAKE_QUEUE, .Undefined))

	contract.create_shader_module = nil // no driver bound
	testing.expect(t, !quad_pipeline_init(p, FAKE_DEVICE, FAKE_QUEUE, .BGRA8_Unorm))
	testing.expect_value(t, _null.next_handle, 0)
}

@(test)
test_nil_and_uninitialised_pipeline :: proc(t: ^testing.T) {
	_install_null_backend()
	quad_pipeline_destroy(nil)
	quad_reset(nil)
	quad_flush(nil)
	testing.expect(t, !quad_draw(nil, FAKE_PASS, 0, 1))
	testing.expect_value(t, quad_push(nil, _sample()), prim.Push_Error.Invalid_Args)

	p := new(Quad_Pipeline)
	defer free(p)
	testing.expect_value(t, quad_push(p, _sample()), prim.Push_Error.Backend_Unavailable)
	quad_flush(p)
	testing.expect(t, !quad_draw(p, FAKE_PASS, 0, 0))
	testing.expect_value(t, _null.writes, 0)
	testing.expect_value(t, _null.draws, 0)
}

@(test)
test_push_flush_draw :: proc(t: ^testing.T) {
	p := _new_pipeline(t)
	defer _free_pipeline(p)

	quad_flush(p)
	testing.expect_value(t, _null.writes, 0)

	for _ in 0 ..< 3 do testing.expect_value(t, quad_push(p, _sample()), prim.Push_Error.None)
	testing.expect(t, !quad_draw(p, FAKE_PASS, 0, 1), "nothing is uploaded yet")

	quad_flush(p)
	testing.expect_value(t, _null.writes, 1)
	testing.expect_value(t, _null.write_size, u64(3 * size_of(Quad_Instance)))
	testing.expect_value(t, _null.write_first, _sample())

	testing.expect(t, quad_draw(p, FAKE_PASS, 1, 2))
	testing.expect_value(t, _null.draw_args, [4]u32{6, 2, 0, 1})

	testing.expect(t, quad_draw(p, FAKE_PASS, 3, 0), "an empty range at the end")
	testing.expect(t, !quad_draw(p, nil, 0, 1))
	testing.expect(t, !quad_draw(p, FAKE_PASS, 2, 2), "past the end")
	testing.expect(t, !quad_draw(p, FAKE_PASS, max(u32), 2), "first + count overflows u32")
	testing.expect_value(t, _null.draws, 1)
}

@(test)
test_draw_only_reaches_uploaded_quads :: proc(t: ^testing.T) {
	p := _new_pipeline(t)
	defer _free_pipeline(p)

	testing.expect_value(t, quad_push(p, _sample()), prim.Push_Error.None)
	quad_flush(p)
	testing.expect_value(t, quad_push(p, _sample()), prim.Push_Error.None)
	testing.expect(t, quad_draw(p, FAKE_PASS, 0, 1))
	testing.expect(t, !quad_draw(p, FAKE_PASS, 0, 2), "the second quad came after the flush")

	quad_reset(p)
	testing.expect_value(t, p.instance_count, 0)
	testing.expect(t, !quad_draw(p, FAKE_PASS, 0, 1), "a quad of the previous frame")
}

@(test)
test_push_overflow_is_an_error :: proc(t: ^testing.T) {
	p := _new_pipeline(t)
	defer _free_pipeline(p)

	for i in 0 ..< DEFAULT_MAX_QUAD_INSTANCES {
		q := _sample()
		q.rect.x = f32(i)
		if err := quad_push(p, q); err != .None {
			testing.expectf(t, false, "push %d: %v", i, err)
			return
		}
	}
	testing.expect_value(t, quad_push(p, _sample()), prim.Push_Error.Full)
	testing.expect_value(t, p.instance_count, DEFAULT_MAX_QUAD_INSTANCES)
	testing.expect_value(t, p.instances[DEFAULT_MAX_QUAD_INSTANCES - 1].rect.x, f32(DEFAULT_MAX_QUAD_INSTANCES - 1))

	quad_flush(p)
	testing.expect_value(t, _null.write_size, _null.buffer_size)

	quad_reset(p)
	testing.expect_value(t, quad_push(p, _sample()), prim.Push_Error.None)
}

@(test)
test_push_rejects_invalid_quads :: proc(t: ^testing.T) {
	p := _new_pipeline(t)
	defer _free_pipeline(p)
	nan, inf := math.nan_f32(), math.inf_f32(1)

	// Each case breaks one float of a valid quad, counted in the order of quad.wgsl.
	Case :: struct {
		name:  string,
		index: int,
		value: f32,
	}
	cases := [?]Case {
		{"x NaN", 0, nan},
		{"y infinite", 1, -inf},
		{"width zero", 2, 0},
		{"width negative", 2, -1},
		{"height zero", 3, 0},
		{"height NaN", 3, nan},
		{"radius negative", 4, -1},
		{"last radius NaN", 7, nan},
		{"radius infinite", 5, inf},
		{"fill not premultiplied", 8, 0.9},
		{"fill negative", 9, -0.1},
		{"fill alpha above 1", 11, 1.5},
		{"fill alpha NaN", 11, nan},
		{"border colour above alpha", 12, 1.5},
		{"border colour NaN", 14, nan},
		{"clip NaN", 18, nan},
		{"clip radius negative", 20, -1},
		{"border width negative", 21, -1},
		{"border width NaN", 21, nan},
		{"screen width zero", 22, 0},
		{"screen height NaN", 23, nan},
		{"top highlight not premultiplied", 24, 0.9},
		{"top highlight negative", 25, -0.1},
		{"top highlight alpha above 1", 27, 1.5},
		{"top highlight alpha NaN", 27, nan},
		{"bottom shade not premultiplied", 28, 0.9},
		{"bottom shade NaN", 30, nan},
		{"bottom shade alpha negative", 31, -0.1},
		{"bottom shade alpha infinite", 31, inf},
		{"pivot x NaN", 32, nan},
		{"pivot x infinite", 32, inf},
		{"pivot y NaN", 33, nan},
		{"pivot y infinite", 33, -inf},
		{"rotation NaN", 34, nan},
		{"rotation infinite", 34, inf},
		{"rotation negative infinite", 34, -inf},
		{"border dash negative", 40, -1},
		{"border dash NaN", 40, nan},
		{"border gap negative", 41, -1},
		{"border gap infinite", 41, inf},
	}
	for c in cases {
		floats := transmute([44]f32)_sample()
		floats[c.index] = c.value
		err := quad_push(p, transmute(Quad_Instance)floats)
		testing.expectf(t, err == .Invalid_Args, "%s: got %v", c.name, err)
	}
	testing.expect_value(t, p.instance_count, 0)
}

@(test)
test_push_accepts_edge_values :: proc(t: ^testing.T) {
	p := _new_pipeline(t)
	defer _free_pipeline(p)

	bare := Quad_Instance{rect = {-50, -50, 0.25, 10}, screen_size = {1, 1}} // off screen, transparent, no clip
	testing.expect_value(t, quad_push(p, bare), prim.Push_Error.None)

	pill := _sample()
	pill.radii = 9999 // the shader limits it to half the shorter side
	pill.border_width = 9999 // the border then covers the whole quad
	pill.clip = {rect = {5, 5, -1, 10}} // no size: no clip
	testing.expect_value(t, quad_push(p, pill), prim.Push_Error.None)

	faded := _sample()
	faded.fill = prim.color_premul_scale_alpha(prim.color_premul_from_u32(0xFFFFFFFF), 0.3)
	testing.expect_value(t, quad_push(p, faded), prim.Push_Error.None)
}

@(test)
test_rotation_reaches_the_gpu_buffer :: proc(t: ^testing.T) {
	p := _new_pipeline(t)
	defer _free_pipeline(p)

	testing.expect_value(t, _sample().rotation, 0) // a quad that names no rotation has none

	// Any finite angle, and a pivot outside the quad or off the screen.
	for angle in ([?]f32{math.PI / 6, -math.PI / 2, 3 * math.TAU}) {
		q := _sample()
		q.rotation = angle
		q.pivot = {-40, 45.5}
		quad_reset(p)
		testing.expect_value(t, quad_push(p, q), prim.Push_Error.None)
		quad_flush(p)
		testing.expect_value(t, _null.write_size, u64(size_of(Quad_Instance)))
		testing.expect_value(t, _null.write_first.rotation, angle)
		testing.expect_value(t, _null.write_first.pivot, [2]f32{-40, 45.5})
		testing.expect_value(t, _null.write_first, q)
	}
}

@(test)
test_push_validates_gradient_mode :: proc(t: ^testing.T) {
	p := _new_pipeline(t)
	defer _free_pipeline(p)

	testing.expect_value(t, _sample().gradient_mode, GRADIENT_NONE) // a quad that names no gradient has none

	for mode in ([?]u32{GRADIENT_NONE, GRADIENT_VERTICAL, GRADIENT_HORIZONTAL}) {
		q := _sample()
		q.gradient_mode = mode
		testing.expect_value(t, quad_push(p, q), prim.Push_Error.None)
	}
	for mode in ([?]u32{GRADIENT_HORIZONTAL + 1, max(u32)}) {
		q := _sample()
		q.gradient_mode = mode
		testing.expect_value(t, quad_push(p, q), prim.Push_Error.Invalid_Args)
	}
	testing.expect_value(t, p.instance_count, 3)
}

@(test)
test_push_validates_fill_end_of_gradients :: proc(t: ^testing.T) {
	p := _new_pipeline(t)
	defer _free_pipeline(p)
	nan, inf := math.nan_f32(), math.inf_f32(1)

	bad_colors := [?]prim.Color_Premul {
		{0.9, 0, 0, 0.5}, // not premultiplied
		{0, -0.1, 0, 0.5},
		{0, 0, nan, 0.5},
		{inf, 0, 0, 1},
		{0, 0, 0, 1.5},
		{0, 0, 0, -0.1},
		{0, 0, 0, nan},
		{0, 0, 0, inf},
	}
	for color in bad_colors {
		q := _sample()
		q.fill_end = color
		for mode in ([?]u32{GRADIENT_VERTICAL, GRADIENT_HORIZONTAL}) {
			q.gradient_mode = mode
			err := quad_push(p, q)
			testing.expectf(t, err == .Invalid_Args, "mode %d, fill_end %v: got %v", mode, color, err)
		}
		testing.expect_value(t, p.instance_count, 0)

		q.gradient_mode = GRADIENT_NONE // fill_end is then unused
		testing.expect_value(t, quad_push(p, q), prim.Push_Error.None)
		quad_reset(p)
	}
}

@(test)
test_gradient_reaches_the_gpu_buffer :: proc(t: ^testing.T) {
	p := _new_pipeline(t)
	defer _free_pipeline(p)

	end := prim.color_premul_from_rgba8(20, 40, 250, 200)
	for mode in ([?]u32{GRADIENT_VERTICAL, GRADIENT_HORIZONTAL}) {
		q := _sample()
		q.gradient_mode = mode
		q.fill_end = end
		quad_reset(p)
		testing.expect_value(t, quad_push(p, q), prim.Push_Error.None)
		quad_flush(p)
		testing.expect_value(t, _null.write_size, u64(size_of(Quad_Instance)))
		testing.expect_value(t, _null.write_first.gradient_mode, mode)
		testing.expect_value(t, _null.write_first.fill_end, end)
		testing.expect_value(t, _null.write_first, q)
	}
}

@(test)
test_steady_frames_do_not_allocate :: proc(t: ^testing.T) {
	p := _new_pipeline(t)
	defer _free_pipeline(p)

	heap, temp: mem.Tracking_Allocator
	mem.tracking_allocator_init(&heap, context.allocator)
	mem.tracking_allocator_init(&temp, context.temp_allocator)
	defer mem.tracking_allocator_destroy(&heap)
	defer mem.tracking_allocator_destroy(&temp)

	failed := 0
	{
		context.allocator = mem.tracking_allocator(&heap)
		context.temp_allocator = mem.tracking_allocator(&temp)
		for _ in 0 ..< 16 {
			quad_reset(p)
			for _ in 0 ..< 256 do if quad_push(p, _sample()) != .None do failed += 1
			quad_flush(p)
			if !quad_draw(p, FAKE_PASS, 0, 256) do failed += 1
		}
	}
	testing.expect_value(t, failed, 0)
	testing.expect_value(t, _null.draws, 16)
	testing.expect_value(t, heap.total_allocation_count, 0)
	testing.expect_value(t, temp.total_allocation_count, 0)
}
