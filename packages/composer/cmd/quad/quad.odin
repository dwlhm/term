package quad

// Rounded rectangles with a fill, an inner border, a directional bevel and a rounded clip
// mask, drawn as instances. All quads of a frame are uploaded once; the caller then draws them range by
// range, between its other primitives.
//
// The distance function and the compositing are in quad.wgsl.

import "base:runtime"
import contract "../../backend"
import "../prim"

QUAD_WGSL :: #load("quad.wgsl")

DEFAULT_MAX_QUAD_INSTANCES :: 4096

Quad_Config :: struct {
	max_instances: int, // 0 uses DEFAULT_MAX_QUAD_INSTANCES
}

@(private)
VERTICES_PER_QUAD :: 6

// Slack for rounding when a premultiplied colour is interpolated: under half an 8-bit step.
@(private)
PREMUL_EPSILON :: f32(1.0 / 1024.0)

// Quad_Instance.gradient_mode, same values as in quad.wgsl. A gradient runs from fill to
// fill_end across rect and turns with the quad.
GRADIENT_NONE :: u32(0) // solid fill
GRADIENT_VERTICAL :: u32(1) // top to bottom
GRADIENT_HORIZONTAL :: u32(2) // left to right

// Quad_Instance is the storage buffer record, byte for byte Quad_Instance in quad.wgsl.
// Lengths are physical pixels with y down.
Quad_Instance :: struct #align (16) {
	rect:          [4]f32, // x, y, w, h
	radii:         [4]f32, // top-left, top-right, bottom-right, bottom-left; at most half the shorter side is used
	fill:          prim.Color_Premul,
	border_color:  prim.Color_Premul,
	clip:          prim.Clip,
	border_width:  f32, // grows inwards from the edge of rect; 0 = no border
	screen_size:   [2]f32,
	// The bevel: the innermost pixel of the edge, over fill and border. Each colour is
	// strongest where the edge faces its way and fades out around the corners; no alpha = none.
	top_highlight: prim.Color_Premul,
	bottom_shade:  prim.Color_Premul,
	// Turns the quad with its border and bevel, but not the clip, around a point on the screen.
	pivot:         [2]f32,
	rotation:      f32, // radians, clockwise; 0 = none, pivot is then unused
	gradient_mode: u32, // one of GRADIENT_*
	fill_end:      prim.Color_Premul, // the fill at the bottom or right edge; unused with GRADIENT_NONE
	border_dash:   [2]f32, // {dash, gap} in physical pixels; <= 0 = solid
	_pad:          [2]f32, // matches WGSL storage stride
}
#assert(size_of(Quad_Instance) == 176)
#assert(size_of(Quad_Instance) % 16 == 0)
#assert(align_of(Quad_Instance) == 16)
#assert(offset_of(Quad_Instance, rect) == 0)
#assert(offset_of(Quad_Instance, radii) == 16)
#assert(offset_of(Quad_Instance, fill) == 32)
#assert(offset_of(Quad_Instance, border_color) == 48)
#assert(offset_of(Quad_Instance, clip) == 64)
#assert(offset_of(prim.Clip, radius) == 16)
#assert(offset_of(Quad_Instance, border_width) == 84)
#assert(offset_of(Quad_Instance, screen_size) == 88)
#assert(offset_of(Quad_Instance, top_highlight) == 96)
#assert(offset_of(Quad_Instance, bottom_shade) == 112)
#assert(offset_of(Quad_Instance, pivot) == 128)
#assert(offset_of(Quad_Instance, rotation) == 136)
#assert(offset_of(Quad_Instance, gradient_mode) == 140)
#assert(offset_of(Quad_Instance, fill_end) == 144)
#assert(offset_of(Quad_Instance, border_dash) == 160)

Quad_Pipeline :: struct {
	device:         contract.Gpu_Device,
	queue:          contract.Gpu_Queue,
	shader_module:  contract.Gpu_ShaderModule,
	pipeline:       contract.Gpu_RenderPipeline,
	bind_layout:    contract.Gpu_BindGroupLayout,
	instance_buf:   contract.Gpu_Buffer,
	bind_group:     contract.Gpu_BindGroup,
	instances:      []Quad_Instance,
	instance_count: int,
	uploaded_count: int, // instances the GPU buffer holds since the last reset
	allocator:      runtime.Allocator,
	available:      bool,
}

// quad_pipeline_init overwrites p: destroy a live pipeline first. On false, p holds nothing.
quad_pipeline_init :: proc(
	p: ^Quad_Pipeline,
	device: contract.Gpu_Device,
	queue: contract.Gpu_Queue,
	format: contract.Gpu_Format,
	cfg: Quad_Config = {},
	allocator := context.allocator,
) -> bool {
	if p == nil do return false
	p^ = {}
	if rawptr(device) == nil || rawptr(queue) == nil || format == .Undefined do return false
	if cfg.max_instances < 0 do return false
	if contract.create_shader_module == nil do return false // no driver bound

	capacity := cfg.max_instances if cfg.max_instances > 0 else DEFAULT_MAX_QUAD_INSTANCES
	p.device = device
	p.queue = queue
	p.allocator = allocator
	if !_create_resources(p, format, capacity) {
		quad_pipeline_destroy(p)
		return false
	}
	p.available = true
	return true
}

@(private)
_create_resources :: proc(p: ^Quad_Pipeline, format: contract.Gpu_Format, capacity: int) -> bool {
	alloc_err: runtime.Allocator_Error
	p.instances, alloc_err = make([]Quad_Instance, capacity, p.allocator)
	if alloc_err != nil do return false

	p.shader_module = contract.create_shader_module(p.device, string(QUAD_WGSL))
	if rawptr(p.shader_module) == nil do return false

	p.pipeline = contract.create_render_pipeline(
		p.device,
		p.shader_module,
		"vs_main",
		p.shader_module,
		"fs_main",
		nil, // corners come from the vertex index
		format,
		.Premultiplied,
		.Triangle_List,
	)
	if rawptr(p.pipeline) == nil do return false

	p.bind_layout = contract.pipeline_get_bind_group_layout(p.pipeline, 0)
	if rawptr(p.bind_layout) == nil do return false

	buf_size := u64(len(p.instances) * size_of(Quad_Instance))
	usage := contract.Gpu_Buffer_Usage.Storage | contract.Gpu_Buffer_Usage.Copy_Dst
	p.instance_buf = contract.create_buffer(p.device, buf_size, usage, false)
	if rawptr(p.instance_buf) == nil do return false

	entries := [?]contract.Gpu_Bind_Entry {
		{binding = 0, buffer = p.instance_buf, size = buf_size, entry_type = .Buffer},
	}
	p.bind_group = contract.create_bind_group(p.device, p.bind_layout, entries[:])
	return rawptr(p.bind_group) != nil
}

quad_pipeline_destroy :: proc(p: ^Quad_Pipeline) {
	if p == nil do return
	if rawptr(p.bind_group) != nil do contract.destroy_bind_group(p.bind_group)
	if rawptr(p.instance_buf) != nil do contract.destroy_buffer(p.instance_buf)
	if rawptr(p.bind_layout) != nil do contract.destroy_bind_group_layout(p.bind_layout)
	if rawptr(p.pipeline) != nil do contract.destroy_render_pipeline(p.pipeline)
	if rawptr(p.shader_module) != nil do contract.destroy_shader_module(p.shader_module)
	delete(p.instances, p.allocator)
	p^ = {}
}

// quad_reset starts a new frame: ranges of the previous one can no longer be drawn.
quad_reset :: proc "contextless" (p: ^Quad_Pipeline) {
	if p == nil do return
	p.instance_count = 0
	p.uploaded_count = 0
}

// quad_push appends one quad; its index is the instance_count from before the call. On an
// error nothing is appended.
@(require_results)
quad_push :: proc "contextless" (p: ^Quad_Pipeline, q: Quad_Instance) -> prim.Push_Error {
	if p == nil do return .Invalid_Args
	if !p.available do return .Backend_Unavailable
	if !_is_valid(q) do return .Invalid_Args
	if p.instance_count >= len(p.instances) do return .Full

	p.instances[p.instance_count] = q
	p.instance_count += 1
	return .None
}

// quad_flush uploads the frame's quads. Call it once per submit: the GPU sees only the last
// upload before the submit.
quad_flush :: proc(p: ^Quad_Pipeline) {
	if p == nil || !p.available || p.instance_count == 0 do return
	contract.write_buffer(
		p.queue,
		p.instance_buf,
		0,
		raw_data(p.instances[:]),
		u64(p.instance_count * size_of(Quad_Instance)),
	)
	p.uploaded_count = p.instance_count
}

// quad_draw draws count quads from first on. False when it cannot: no pipeline or pass, or
// the range reaches past what quad_flush uploaded. An empty range is true and draws nothing.
quad_draw :: proc(p: ^Quad_Pipeline, pass: contract.Gpu_RenderPassEncoder, first, count: u32) -> bool {
	if p == nil || !p.available || rawptr(pass) == nil do return false
	if u64(first) + u64(count) > u64(p.uploaded_count) do return false
	if count == 0 do return true
	contract.render_set_pipeline(pass, p.pipeline)
	contract.render_set_bind_group(pass, 0, p.bind_group)
	contract.render_draw_range(pass, VERTICES_PER_QUAD, count, 0, first)
	return true
}

@(private)
_is_valid :: proc "contextless" (q: Quad_Instance) -> bool {
	if !_is_finite(q.rect) || q.rect[2] <= 0 || q.rect[3] <= 0 do return false
	for r in q.radii do if !_is_length(r) do return false
	if !_is_premul(q.fill) || !_is_premul(q.border_color) do return false
	if q.gradient_mode > GRADIENT_HORIZONTAL do return false
	if q.gradient_mode != GRADIENT_NONE && !_is_premul(q.fill_end) do return false
	if !_is_premul(q.top_highlight) || !_is_premul(q.bottom_shade) do return false
	// A clip without a size is valid: it means no clip (prim.Clip).
	if !_is_finite(q.clip.rect) || !_is_length(q.clip.radius) do return false
	if !_is_length(q.border_width) do return false
	for d in q.border_dash do if !_is_length(d) do return false
	for s in q.screen_size do if !_is_length(s) || s == 0 do return false
	if !_is_finite({q.pivot.x, q.pivot.y, q.rotation, 0}) do return false
	return true
}

// Comparisons with NaN are false, so these also reject NaN.
@(private)
_is_length :: proc "contextless" (v: f32) -> bool {
	return v >= 0 && v <= max(f32)
}

@(private)
_is_finite :: proc "contextless" (v: [4]f32) -> bool {
	for c in v do if !(abs(c) <= max(f32)) do return false
	return true
}

@(private)
_is_premul :: proc "contextless" (c: prim.Color_Premul) -> bool {
	if !(c.a >= 0 && c.a <= 1) do return false
	for v in c.rgb do if !(v >= 0 && v <= c.a + PREMUL_EPSILON) do return false
	return true
}
