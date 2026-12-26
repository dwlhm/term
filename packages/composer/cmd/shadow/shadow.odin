package shadow

// Outer box shadows of rounded rectangles, one instanced quad each.
//
// Rules: CSS Backgrounds and Borders Module Level 3, https://www.w3.org/TR/css-backgrounds-3/
// - § 6.1.1: "The shadow is drawn outside the border edge only: it is clipped inside the
//   border-box of the element."
// - § 6.1.2: "each pixel being within 5% of [...] a Gaussian blur with a standard deviation
//   equal to half the blur radius."
// The shader (shadow.wgsl) names the source of the blur's formula.
//
// All shadows of a frame are uploaded once; the caller then draws them range by range.
// Nothing here allocates.

import "base:runtime"
import "core:math"
import contract "../../backend"
import "../prim"

SHADOW_WGSL :: #load("shadow.wgsl")

DEFAULT_MAX_SHADOW_INSTANCES :: 1024

Shadow_Config :: struct {
	max_instances: int, // 0 uses DEFAULT_MAX_SHADOW_INSTANCES
}

// Shadow describes one shadow in physical pixels, with the terms of CSS box-shadow.
Shadow :: struct {
	box:      [4]f32, // border box of the element casting the shadow: x, y, w, h
	radius:   f32, // corner radius of box
	offset:   [2]f32, // turns with the box
	blur:     f32, // CSS blur radius: twice the standard deviation; 0 gives a sharp edge
	spread:   f32, // grows the shadow on every side; negative shrinks it
	color:    prim.Color_Premul,
	clip:     prim.Clip, // fixed to the screen: rotation does not turn it
	rotation: f32, // radians, clockwise on screen (y points down); turns box and shadow around pivot
	pivot:    [2]f32, // screen position in physical pixels
}

// Shadow_Instance is the storage buffer record; its layout matches Shadow_Instance in shadow.wgsl.
Shadow_Instance :: struct #align (16) {
	box:           [4]f32,
	color:         [4]f32,
	clip_rect:     [4]f32,
	offset:        [2]f32,
	spread:        f32,
	sigma:         f32,
	screen_size:   [2]f32,
	radius:        f32,
	shadow_radius: f32,
	clip_radius:   f32,
	rotation:      f32,
	pivot:         [2]f32,
}
#assert(size_of(Shadow_Instance) == 96)
#assert(align_of(Shadow_Instance) == 16)
#assert(offset_of(Shadow_Instance, box) == 0)
#assert(offset_of(Shadow_Instance, color) == 16)
#assert(offset_of(Shadow_Instance, clip_rect) == 32)
#assert(offset_of(Shadow_Instance, offset) == 48)
#assert(offset_of(Shadow_Instance, spread) == 56)
#assert(offset_of(Shadow_Instance, sigma) == 60)
#assert(offset_of(Shadow_Instance, screen_size) == 64)
#assert(offset_of(Shadow_Instance, radius) == 72)
#assert(offset_of(Shadow_Instance, shadow_radius) == 76)
#assert(offset_of(Shadow_Instance, clip_radius) == 80)
#assert(offset_of(Shadow_Instance, rotation) == 84)
#assert(offset_of(Shadow_Instance, pivot) == 88)

Shadow_Pipeline :: struct {
	device:         contract.Gpu_Device,
	queue:          contract.Gpu_Queue,
	pipeline:       contract.Gpu_RenderPipeline,
	bind_layout:    contract.Gpu_BindGroupLayout,
	shader_module:  contract.Gpu_ShaderModule,
	instance_buf:   contract.Gpu_Buffer,
	bind_group:     contract.Gpu_BindGroup,
	instances:      []Shadow_Instance,
	instance_count: int,
	allocator:      runtime.Allocator,
	available:      bool,
}

shadow_pipeline_init :: proc(
	p: ^Shadow_Pipeline,
	device: contract.Gpu_Device,
	queue: contract.Gpu_Queue,
	format: contract.Gpu_Format,
	cfg: Shadow_Config = {},
	allocator := context.allocator,
) -> bool {
	if p == nil || rawptr(device) == nil || rawptr(queue) == nil || cfg.max_instances < 0 do return false

	p^ = {}
	p.device = device
	p.queue = queue
	p.allocator = allocator
	defer if !p.available do shadow_pipeline_destroy(p)

	capacity := cfg.max_instances if cfg.max_instances > 0 else DEFAULT_MAX_SHADOW_INSTANCES
	alloc_err: runtime.Allocator_Error
	p.instances, alloc_err = make([]Shadow_Instance, capacity, allocator)
	if alloc_err != nil do return false

	p.shader_module = contract.create_shader_module(device, string(SHADOW_WGSL))
	if rawptr(p.shader_module) == nil do return false

	p.pipeline = contract.create_render_pipeline(
		device,
		p.shader_module,
		"vs_main",
		p.shader_module,
		"fs_main",
		nil, // the vertex shader makes the quad from the vertex index
		format,
		.Premultiplied,
		.Triangle_List,
	)
	if rawptr(p.pipeline) == nil do return false

	// The pipeline's own layout: WebGPU accepts no other for a pipeline made without one.
	p.bind_layout = contract.pipeline_get_bind_group_layout(p.pipeline, 0)
	if rawptr(p.bind_layout) == nil do return false

	buf_size := u64(len(p.instances) * size_of(Shadow_Instance))
	p.instance_buf = contract.create_buffer(device, buf_size, .Storage | .Copy_Dst, false)
	if rawptr(p.instance_buf) == nil do return false

	entries := []contract.Gpu_Bind_Entry{
		{binding = 0, buffer = p.instance_buf, size = buf_size, entry_type = .Buffer},
	}
	p.bind_group = contract.create_bind_group(device, p.bind_layout, entries)
	if rawptr(p.bind_group) == nil do return false

	p.available = true
	return true
}

shadow_pipeline_destroy :: proc(p: ^Shadow_Pipeline) {
	if p == nil do return
	if rawptr(p.bind_group) != nil do contract.destroy_bind_group(p.bind_group)
	if rawptr(p.instance_buf) != nil do contract.destroy_buffer(p.instance_buf)
	if rawptr(p.bind_layout) != nil do contract.destroy_bind_group_layout(p.bind_layout)
	if rawptr(p.pipeline) != nil do contract.destroy_render_pipeline(p.pipeline)
	if rawptr(p.shader_module) != nil do contract.destroy_shader_module(p.shader_module)
	delete(p.instances, p.allocator)
	p^ = {}
}

shadow_pipeline_reset :: proc(p: ^Shadow_Pipeline) {
	if p != nil do p.instance_count = 0
}

// shadow_push appends one shadow for a render target of screen_size pixels. On success it
// always adds exactly one instance, also for a shadow that paints nothing, so the caller can
// count draw ranges by pushes. On error nothing is added.
shadow_push :: proc(p: ^Shadow_Pipeline, s: Shadow, screen_size: [2]f32) -> prim.Push_Error {
	if p == nil do return .Invalid_Args
	if !p.available do return .Backend_Unavailable
	if !_shadow_valid(s, screen_size) do return .Invalid_Args
	if p.instance_count >= len(p.instances) do return .Full

	// § 4.5: corner curves must not overlap.
	radius := min(s.radius, min(s.box[2], s.box[3]) * 0.5)
	p.instances[p.instance_count] = {
		box           = s.box,
		color         = s.color,
		clip_rect     = s.clip.rect,
		offset        = s.offset,
		spread        = s.spread,
		sigma         = s.blur * 0.5,
		screen_size   = screen_size,
		radius        = radius,
		shadow_radius = shadow_corner_radius(radius, s.spread),
		clip_radius   = s.clip.radius,
		rotation      = s.rotation,
		pivot         = s.pivot,
	}
	p.instance_count += 1
	return .None
}

// shadow_corner_radius is the corner radius of the shadow's shape. § 6.1.1: the box's radius
// plus the spread, floored at zero; when the radius is less than the spread, the spread "is
// first multiplied by the proportion 1 + (r-1)^3, where r is the ratio of the border radius to
// the spread distance", which keeps square corners square.
shadow_corner_radius :: proc "contextless" (radius, spread: f32) -> f32 {
	if radius >= spread do return max(radius + spread, 0)
	k := radius / spread - 1
	return radius + spread * (1 + k * k * k)
}

shadow_flush :: proc(p: ^Shadow_Pipeline) {
	if p == nil || !p.available || p.instance_count <= 0 do return
	contract.write_buffer(
		p.queue,
		p.instance_buf,
		0,
		raw_data(p.instances[:]),
		u64(p.instance_count * size_of(Shadow_Instance)),
	)
}

// shadow_draw draws count shadows from first on; shadow_flush must have uploaded them.
shadow_draw :: proc(p: ^Shadow_Pipeline, pass: contract.Gpu_RenderPassEncoder, first, count: u32) {
	if p == nil || !p.available || rawptr(pass) == nil || count == 0 do return
	contract.render_set_pipeline(pass, p.pipeline)
	contract.render_set_bind_group(pass, 0, p.bind_group)
	contract.render_draw_range(pass, 6, count, 0, first)
}

@(private = "file")
_shadow_valid :: proc(s: Shadow, screen_size: [2]f32) -> bool {
	for v in s.box do if !_finite(v) do return false
	for v in s.offset do if !_finite(v) do return false
	for v in s.clip.rect do if !_finite(v) do return false
	for v in s.pivot do if !_finite(v) do return false
	if !_finite(s.rotation) do return false
	for v in screen_size do if !_finite(v) || v <= 0 do return false
	if !_finite(s.radius) || !_finite(s.blur) || !_finite(s.spread) || !_finite(s.clip.radius) do return false
	if s.box[2] < 0 || s.box[3] < 0 || s.radius < 0 || s.blur < 0 || s.clip.radius < 0 do return false

	// Premultiplied: no channel above alpha. NaN fails the comparisons.
	a := s.color[3]
	if !(a >= 0 && a <= 1) do return false
	for c in s.color.rgb do if !(c >= 0 && c <= a) do return false
	return true
}

@(private = "file")
_finite :: proc "contextless" (v: f32) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}
