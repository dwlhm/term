package cmd_image

import "core:math"
import "core:mem"
import "core:reflect"
import "core:strings"
import "core:sync"
import "core:testing"

import contract "../../backend"
import "../prim"

// A backend that only counts and records. Handles are 1, 2, 3, ... so each one is unique.
@(private = "file")
MAX_HANDLES :: 4096

@(private = "file")
Fake_Draw :: struct {
	group:        contract.Gpu_BindGroup,
	first, count: u32,
}

@(private = "file")
Fake_Gpu :: struct {
	next:             uintptr,
	alive:            [MAX_HANDLES]bool,
	live:             int,
	bad_destroys:     int, // of a handle that is not alive
	dead_binds:       int, // a destroyed group set on a pass
	groups_made:      int,
	groups_destroyed: int,
	creates:          int,
	fail_create:      int, // the create call that returns nil, counted from 1; 0 for none
	blend:            contract.Gpu_Blend_Mode,
	bound:            contract.Gpu_BindGroup,
	pipelines_set:    int,
	draws:            [16]Fake_Draw,
	draw_count:       int,
	write_offset:     u64,
	write_size:       u64,
	writes:           int,
}

@(private = "file")
gpu: Fake_Gpu
@(private = "file")
gpu_lock: sync.Mutex // the backend's procs are globals: one test at a time

@(private = "file")
_make :: proc() -> rawptr {
	gpu.creates += 1
	if gpu.creates == gpu.fail_create do return nil
	gpu.next += 1
	gpu.alive[gpu.next] = true
	gpu.live += 1
	return rawptr(gpu.next)
}

@(private = "file")
_drop :: proc(h: rawptr) {
	if !gpu.alive[uintptr(h)] {
		gpu.bad_destroys += 1
		return
	}
	gpu.alive[uintptr(h)] = false
	gpu.live -= 1
}

@(private = "file")
DEVICE :: contract.Gpu_Device(uintptr(0xD000))
@(private = "file")
QUEUE :: contract.Gpu_Queue(uintptr(0xE000))
@(private = "file")
PASS :: contract.Gpu_RenderPassEncoder(uintptr(0xF000))

@(private = "file")
_fake_bind :: proc() {
	contract.create_shader_module = proc(_: contract.Gpu_Device, _: string) -> contract.Gpu_ShaderModule {
		return contract.Gpu_ShaderModule(_make())
	}
	contract.destroy_shader_module = proc(h: contract.Gpu_ShaderModule) {_drop(rawptr(h))}
	contract.create_render_pipeline = proc(
		_: contract.Gpu_Device,
		_: contract.Gpu_ShaderModule,
		_: string,
		_: contract.Gpu_ShaderModule,
		_: string,
		_: []contract.Gpu_Vertex_Layout,
		_: contract.Gpu_Format,
		blend: contract.Gpu_Blend_Mode,
		_: contract.Gpu_Primitive_Topology,
	) -> contract.Gpu_RenderPipeline {
		gpu.blend = blend
		return contract.Gpu_RenderPipeline(_make())
	}
	contract.destroy_render_pipeline = proc(h: contract.Gpu_RenderPipeline) {_drop(rawptr(h))}
	contract.pipeline_get_bind_group_layout = proc(_: contract.Gpu_RenderPipeline, _: u32) -> contract.Gpu_BindGroupLayout {
		return contract.Gpu_BindGroupLayout(_make())
	}
	contract.destroy_bind_group_layout = proc(h: contract.Gpu_BindGroupLayout) {_drop(rawptr(h))}
	contract.create_sampler = proc(_: contract.Gpu_Device) -> contract.Gpu_Sampler {
		return contract.Gpu_Sampler(_make())
	}
	contract.destroy_sampler = proc(h: contract.Gpu_Sampler) {_drop(rawptr(h))}
	contract.create_buffer = proc(_: contract.Gpu_Device, _: u64, _: contract.Gpu_Buffer_Usage, _: bool) -> contract.Gpu_Buffer {
		return contract.Gpu_Buffer(_make())
	}
	contract.destroy_buffer = proc(h: contract.Gpu_Buffer) {_drop(rawptr(h))}
	contract.write_buffer = proc(_: contract.Gpu_Queue, _: contract.Gpu_Buffer, offset: u64, _: rawptr, size: u64) {
		gpu.writes += 1
		gpu.write_offset = offset
		gpu.write_size = size
	}
	contract.create_bind_group = proc(_: contract.Gpu_Device, _: contract.Gpu_BindGroupLayout, _: []contract.Gpu_Bind_Entry) -> contract.Gpu_BindGroup {
		h := _make()
		if h != nil do gpu.groups_made += 1
		return contract.Gpu_BindGroup(h)
	}
	contract.destroy_bind_group = proc(h: contract.Gpu_BindGroup) {
		gpu.groups_destroyed += 1
		_drop(rawptr(h))
	}
	contract.render_set_pipeline = proc(_: contract.Gpu_RenderPassEncoder, _: contract.Gpu_RenderPipeline) {
		gpu.pipelines_set += 1
	}
	contract.render_set_bind_group = proc(_: contract.Gpu_RenderPassEncoder, index: u32, group: contract.Gpu_BindGroup) {
		if !gpu.alive[uintptr(rawptr(group))] do gpu.dead_binds += 1
		if index == TEXTURE_GROUP do gpu.bound = group
	}
	contract.render_draw_range = proc(_: contract.Gpu_RenderPassEncoder, _, count, _, first: u32) {
		gpu.draws[gpu.draw_count] = {group = gpu.bound, first = first, count = count}
		gpu.draw_count += 1
	}
}

@(private = "file")
_setup :: proc(t: ^testing.T) -> ^Image_Pipeline {
	sync.mutex_lock(&gpu_lock)
	gpu = {}
	_fake_bind()
	p := new(Image_Pipeline)
	testing.expect(t, image_pipeline_init(p, DEVICE, QUEUE, .BGRA8_Unorm))
	image_begin(p, {800, 600})
	return p
}

// _teardown also checks that every GPU object was destroyed exactly once.
@(private = "file")
_teardown :: proc(t: ^testing.T, p: ^Image_Pipeline) {
	image_pipeline_destroy(p)
	testing.expect_value(t, gpu.live, 0)
	testing.expect_value(t, gpu.bad_destroys, 0)
	testing.expect_value(t, gpu.dead_binds, 0)
	free(p)
	sync.mutex_unlock(&gpu_lock)
}

@(private = "file")
_source :: proc(key: u64, version: u32 = 1) -> Image_Source {
	return {key = key, version = version, view = contract.Gpu_TextureView(uintptr(0x1000 + key))}
}

@(private = "file")
IMG :: Image{rect = {10, 20, 100, 50}, uv = UV_FULL, opacity = 1}

@(private = "file")
_cached :: proc(p: ^Image_Pipeline, key: u64, version: u32 = 1) -> bool {
	for e in p.cache do if rawptr(e.group) != nil && e.key == key && e.version == version do return true
	return false
}

@(test)
test_cache_hit_allocates_nothing :: proc(t: ^testing.T) {
	p := _setup(t)
	defer _teardown(t, p)
	for key in u64(0) ..< 8 do testing.expect_value(t, image_push(p, _source(key), IMG), prim.Push_Error.None)
	made := gpu.groups_made
	creates := gpu.creates

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	failed := 0
	{
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = context.allocator
		for _ in 0 ..< 100 {
			image_begin(p, {800, 600})
			for key in u64(0) ..< 8 do if image_push(p, _source(key), IMG) != .None do failed += 1
			image_flush(p)
			gpu.draw_count = 0
			if !image_draw(p, PASS, 0, 8) do failed += 1
		}
	}
	testing.expect_value(t, failed, 0)
	testing.expect_value(t, track.total_allocation_count, 0)
	testing.expect_value(t, gpu.groups_made, made)
	testing.expect_value(t, gpu.creates, creates)
	testing.expect_value(t, gpu.groups_destroyed, 0)
}

@(test)
test_new_version_replaces_group :: proc(t: ^testing.T) {
	p := _setup(t)
	defer _teardown(t, p)
	testing.expect_value(t, image_push(p, _source(7, 1), IMG), prim.Push_Error.None)
	old := p.groups[0]
	made := gpu.groups_made

	image_begin(p, {800, 600})
	testing.expect_value(t, image_push(p, _source(7, 2), IMG), prim.Push_Error.None)
	testing.expect_value(t, gpu.groups_made, made + 1)
	testing.expect_value(t, gpu.groups_destroyed, 1)
	testing.expect(t, !gpu.alive[uintptr(rawptr(old))])
	testing.expect(t, p.groups[0] != old)
	testing.expect(t, !_cached(p, 7, 1) && _cached(p, 7, 2))
}

@(test)
test_two_versions_in_one_frame :: proc(t: ^testing.T) {
	p := _setup(t)
	defer _teardown(t, p)
	testing.expect_value(t, image_push(p, _source(7, 1), IMG), prim.Push_Error.None)
	testing.expect_value(t, image_push(p, _source(7, 2), IMG), prim.Push_Error.None)
	testing.expect_value(t, gpu.groups_destroyed, 0) // the first instance still needs its group
	image_flush(p)
	testing.expect(t, image_draw(p, PASS, 0, 2))
	testing.expect_value(t, gpu.draw_count, 2)

	image_begin(p, {800, 600})
	testing.expect_value(t, image_push(p, _source(7, 2), IMG), prim.Push_Error.None)
	testing.expect_value(t, gpu.groups_destroyed, 1) // a hit also drops the old version
	testing.expect(t, !_cached(p, 7, 1) && _cached(p, 7, 2))
}

@(test)
test_full_cache_evicts_least_recently_used :: proc(t: ^testing.T) {
	p := _setup(t)
	defer _teardown(t, p)
	for key in u64(0) ..< DEFAULT_IMAGE_CACHE_CAPACITY do testing.expect_value(t, image_push(p, _source(key), IMG), prim.Push_Error.None)
	testing.expect_value(t, gpu.groups_destroyed, 0)

	image_begin(p, {800, 600})
	testing.expect_value(t, image_push(p, _source(0), IMG), prim.Push_Error.None) // now 1 is the oldest
	testing.expect_value(t, image_push(p, _source(1000), IMG), prim.Push_Error.None)
	testing.expect_value(t, gpu.groups_destroyed, 1)
	testing.expect(t, _cached(p, 0) && !_cached(p, 1) && _cached(p, 2) && _cached(p, 1000))
}

@(test)
test_frame_never_loses_its_own_groups :: proc(t: ^testing.T) {
	p := _setup(t)
	defer _teardown(t, p)
	for key in u64(0) ..< DEFAULT_IMAGE_CACHE_CAPACITY do testing.expect_value(t, image_push(p, _source(key), IMG), prim.Push_Error.None)
	testing.expect_value(t, image_push(p, _source(1000), IMG), prim.Push_Error.Full)
	testing.expect_value(t, image_push(p, _source(0, 2), IMG), prim.Push_Error.Full)
	testing.expect_value(t, gpu.groups_destroyed, 0)
	testing.expect_value(t, p.count, DEFAULT_IMAGE_CACHE_CAPACITY)
	testing.expect_value(t, image_push(p, _source(0), IMG), prim.Push_Error.None) // a hit still fits

	image_begin(p, {800, 600})
	testing.expect_value(t, image_push(p, _source(1000), IMG), prim.Push_Error.None)
}

@(test)
test_instance_overflow :: proc(t: ^testing.T) {
	p := _setup(t)
	defer _teardown(t, p)
	for _ in 0 ..< DEFAULT_MAX_IMAGE_INSTANCES do testing.expect_value(t, image_push(p, _source(1), IMG), prim.Push_Error.None)
	made := gpu.groups_made
	testing.expect_value(t, image_push(p, _source(2), IMG), prim.Push_Error.Full)
	testing.expect_value(t, p.count, DEFAULT_MAX_IMAGE_INSTANCES)
	testing.expect_value(t, gpu.groups_made, made)
	image_begin(p, {800, 600})
	testing.expect_value(t, image_push(p, _source(2), IMG), prim.Push_Error.None)
}

@(test)
test_invalid_args :: proc(t: ^testing.T) {
	p := _setup(t)
	defer _teardown(t, p)
	made := gpu.groups_made
	nan, inf := math.nan_f32(), math.inf_f32(1)

	bad := [?]Image{
		{rect = {0, 0, 0, 10}, uv = UV_FULL, opacity = 1},
		{rect = {0, 0, 10, -1}, uv = UV_FULL, opacity = 1},
		{rect = {nan, 0, 10, 10}, uv = UV_FULL, opacity = 1},
		{rect = {0, 0, inf, 10}, uv = UV_FULL, opacity = 1},
		{rect = {0, 0, 10, 10}, uv = {0, 0, nan, 1}, opacity = 1},
		{rect = {0, 0, 10, 10}, uv = UV_FULL, opacity = nan},
		{rect = {0, 0, 10, 10}, uv = UV_FULL, opacity = 1, radii = {0, 0, 0, -1}},
		{rect = {0, 0, 10, 10}, uv = UV_FULL, opacity = 1, radii = {inf, 0, 0, 0}},
		{rect = {0, 0, 10, 10}, uv = UV_FULL, opacity = 1, clip = {{0, 0, nan, 5}, 0}},
		{rect = {0, 0, 10, 10}, uv = UV_FULL, opacity = 1, clip = {{0, 0, 5, 5}, -1}},
		{rect = {0, 0, 10, 10}, uv = UV_FULL, opacity = 1, rotation = nan},
		{rect = {0, 0, 10, 10}, uv = UV_FULL, opacity = 1, rotation = inf},
		{rect = {0, 0, 10, 10}, uv = UV_FULL, opacity = 1, rotation = -inf},
		{rect = {0, 0, 10, 10}, uv = UV_FULL, opacity = 1, pivot = {nan, 0}},
		{rect = {0, 0, 10, 10}, uv = UV_FULL, opacity = 1, pivot = {0, nan}},
		{rect = {0, 0, 10, 10}, uv = UV_FULL, opacity = 1, pivot = {inf, 0}},
		{rect = {0, 0, 10, 10}, uv = UV_FULL, opacity = 1, pivot = {0, -inf}},
	}
	for img, i in bad do testing.expectf(t, image_push(p, _source(1), img) == .Invalid_Args, "bad image %d was taken", i)
	testing.expect_value(t, image_push(p, {key = 1}, IMG), prim.Push_Error.Invalid_Args)
	testing.expect_value(t, image_push(nil, _source(1), IMG), prim.Push_Error.Invalid_Args)
	for size in ([?][2]f32{{0, 600}, {800, -1}, {nan, 600}}) {
		image_begin(p, size)
		testing.expect_value(t, image_push(p, _source(1), IMG), prim.Push_Error.Invalid_Args)
	}
	testing.expect_value(t, p.count, 0)
	testing.expect_value(t, gpu.groups_made, made)
}

@(test)
test_instance_values :: proc(t: ^testing.T) {
	p := _setup(t)
	defer _teardown(t, p)
	img := IMG
	img.radii = {1, 25, 26, 900} // half the shorter side is 25
	img.clip = {{5, 6, 40, 20}, 99}
	img.opacity = 3
	testing.expect_value(t, image_push(p, _source(1), img), prim.Push_Error.None)
	got := p.instances[0]
	testing.expect_value(t, got.rect, img.rect)
	testing.expect_value(t, got.uv, UV_FULL)
	testing.expect_value(t, got.radii, [4]f32{1, 25, 25, 25})
	testing.expect_value(t, got.clip_rect, img.clip.rect)
	testing.expect_value(t, got.clip_radius, 10)
	testing.expect_value(t, got.opacity, 1)
	testing.expect_value(t, got.screen_size, [2]f32{800, 600})

	img.clip = {{0, 0, -4, 10}, 3} // no clip
	testing.expect_value(t, image_push(p, _source(1), img), prim.Push_Error.None)
	testing.expect_value(t, p.instances[1].clip_radius, 0)
}

@(test)
test_rotated_instance_values :: proc(t: ^testing.T) {
	p := _setup(t)
	defer _teardown(t, p)
	testing.expect_value(t, image_push(p, _source(1), IMG), prim.Push_Error.None)
	plain := p.instances[0]
	testing.expect_value(t, plain.rotation, 0)
	testing.expect_value(t, plain.pivot, [2]f32{})

	// Any finite angle and pivot is taken as is, also more than a turn or off the screen.
	for angle in ([?]f32{math.PI / 6, -math.PI / 2, 3 * math.TAU}) {
		image_begin(p, {800, 600})
		img := IMG
		img.rotation = angle
		img.pivot = {-60, 945}
		testing.expect_value(t, image_push(p, _source(1), img), prim.Push_Error.None)
		want := plain // rect, uv and the rest stay unrotated
		want.rotation = angle
		want.pivot = {-60, 945}
		testing.expect_value(t, p.instances[0], want)
	}
}

// Works out the offsets of image.wgsl's struct by WGSL's rules and compares every field.
@(test)
test_instance_layout_matches_wgsl :: proc(t: ^testing.T) {
	HEAD :: "struct Image_Instance {"
	body := IMAGE_WGSL
	start := strings.index(body, HEAD)
	if !testing.expect(t, start >= 0) do return
	body = body[start + len(HEAD):]
	end := strings.index(body, "}")
	if !testing.expect(t, end >= 0) do return
	body = body[:end]

	names := reflect.struct_field_names(Image_Instance)
	offsets := reflect.struct_field_offsets(Image_Instance)
	types := reflect.struct_field_types(Image_Instance)
	at, fields, max_align := 0, 0, 1
	for line in strings.split_lines_iterator(&body) {
		code := line
		if comment := strings.index(code, "//"); comment >= 0 do code = code[:comment]
		code = strings.trim_right(strings.trim_space(code), ",")
		if code == "" do continue
		colon := strings.index(code, ":")
		if !testing.expectf(t, colon > 0 && fields < len(names), "unexpected WGSL field %q", code) do return

		size, align: int
		switch type := strings.trim_space(code[colon + 1:]); type {
		case "f32":
			size, align = 4, 4
		case "vec2<f32>":
			size, align = 8, 8
		case "vec4<f32>":
			size, align = 16, 16
		case:
			testing.expectf(t, false, "no layout rule here for WGSL type %q", type)
			return
		}
		at = mem.align_forward_int(at, align)
		testing.expect_value(t, names[fields], code[:colon])
		testing.expect_value(t, int(offsets[fields]), at)
		testing.expect_value(t, types[fields].size, size)
		at += size
		max_align = max(max_align, align)
		fields += 1
	}
	testing.expect_value(t, fields, len(names))
	testing.expect_value(t, size_of(Image_Instance), mem.align_forward_int(at, max_align))
	testing.expect_value(t, align_of(Image_Instance), max_align)
}

@(test)
test_draw_merges_runs_and_checks_range :: proc(t: ^testing.T) {
	p := _setup(t)
	defer _teardown(t, p)
	testing.expect_value(t, gpu.blend, contract.Gpu_Blend_Mode.Premultiplied)
	for key in ([?]u64{1, 1, 2, 1}) do testing.expect_value(t, image_push(p, _source(key), IMG), prim.Push_Error.None)
	testing.expect(t, !image_draw(p, PASS, 0, 4)) // not uploaded yet
	image_flush(p)
	image_flush(p) // nothing new
	testing.expect_value(t, gpu.writes, 1)
	testing.expect_value(t, gpu.write_size, 4 * size_of(Image_Instance))

	testing.expect(t, !image_draw(p, PASS, 1, 4))
	testing.expect(t, !image_draw(p, PASS, max(u32), 2))
	testing.expect(t, !image_draw(p, nil, 0, 4))
	testing.expect(t, image_draw(p, PASS, 4, 0))
	testing.expect_value(t, gpu.pipelines_set, 0)

	testing.expect(t, image_draw(p, PASS, 0, 4))
	testing.expect_value(t, gpu.draw_count, 3)
	testing.expect_value(t, gpu.draws[0], Fake_Draw{p.groups[0], 0, 2})
	testing.expect_value(t, gpu.draws[1], Fake_Draw{p.groups[2], 2, 1})
	testing.expect_value(t, gpu.draws[2], Fake_Draw{p.groups[0], 3, 1})

	testing.expect_value(t, image_push(p, _source(3), IMG), prim.Push_Error.None)
	image_flush(p)
	testing.expect_value(t, gpu.write_offset, 4 * size_of(Image_Instance))
	testing.expect_value(t, gpu.write_size, size_of(Image_Instance))
}

@(test)
test_failed_bind_group_keeps_cache :: proc(t: ^testing.T) {
	p := _setup(t)
	defer _teardown(t, p)
	for key in u64(0) ..< DEFAULT_IMAGE_CACHE_CAPACITY do testing.expect_value(t, image_push(p, _source(key), IMG), prim.Push_Error.None)
	image_begin(p, {800, 600})
	gpu.fail_create = gpu.creates + 1
	testing.expect_value(t, image_push(p, _source(1000), IMG), prim.Push_Error.Backend_Unavailable)
	testing.expect_value(t, p.count, 0)
	testing.expect_value(t, gpu.groups_destroyed, 0)
	testing.expect(t, _cached(p, 0))
	testing.expect_value(t, image_push(p, _source(1000), IMG), prim.Push_Error.None) // works again
}

@(test)
test_failed_init_leaves_nothing :: proc(t: ^testing.T) {
	p := _setup(t)
	defer _teardown(t, p)
	steps := gpu.creates
	image_pipeline_destroy(p)
	for step in 1 ..= steps {
		gpu = {fail_create = step}
		testing.expectf(t, !image_pipeline_init(p, DEVICE, QUEUE, .BGRA8_Unorm), "init passed with create %d failing", step)
		testing.expect(t, !p.available)
		testing.expect_value(t, gpu.live, 0)
		testing.expect_value(t, gpu.bad_destroys, 0)
	}
}

// Without a device no backend proc may be called.
@(test)
test_null_backend_lifecycle :: proc(t: ^testing.T) {
	p := new(Image_Pipeline)
	defer free(p)
	testing.expect(t, !image_pipeline_init(p, nil, nil, .BGRA8_Unorm))
	testing.expect(t, !image_pipeline_init(p, DEVICE, nil, .BGRA8_Unorm))
	testing.expect(t, !image_pipeline_init(nil, DEVICE, QUEUE, .BGRA8_Unorm))
	image_begin(p, {800, 600})
	testing.expect_value(t, image_push(p, _source(1), IMG), prim.Push_Error.Backend_Unavailable)
	image_flush(p)
	testing.expect(t, !image_draw(p, PASS, 0, 0))
	image_pipeline_destroy(p)
	image_pipeline_destroy(p)
	image_begin(nil, {1, 1})
	image_flush(nil)
	testing.expect(t, !image_draw(nil, PASS, 0, 1))
	image_pipeline_destroy(nil)
}
