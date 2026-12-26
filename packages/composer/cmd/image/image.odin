package cmd_image

// Pictures: premultiplied textures with rounded corners and a rounded clip mask.
//
// A frame is: image_begin, image_push per picture, image_flush, then image_draw range by
// range between the other pipelines' draws, all before one submit.
//
// Invariants:
// - Textures hold premultiplied RGBA; nothing here divides by alpha.
// - A bind group pushed in this frame lives at least until the next image_begin.
// - Pushing pictures that are already cached allocates nothing and makes no GPU object.

import "base:runtime"
import "core:math"

import contract "../../backend"
import "../prim"

IMAGE_WGSL :: #load("image.wgsl", string)

DEFAULT_MAX_IMAGE_INSTANCES  :: 1024
DEFAULT_IMAGE_CACHE_CAPACITY :: 64

Image_Config :: struct {
	max_instances:  int, // 0 uses DEFAULT_MAX_IMAGE_INSTANCES
	cache_capacity: int, // 0 uses DEFAULT_IMAGE_CACHE_CAPACITY
}

UV_FULL :: [4]f32{0, 0, 1, 1}

@(private)
VERTICES_PER_IMAGE :: 6
@(private)
INSTANCE_GROUP :: 0 // @group of the instance buffer
@(private)
TEXTURE_GROUP :: 1 // @group of the picture and its sampler

// Image is one picture to draw, in physical pixels.
Image :: struct {
	rect:     [4]f32, // x, y, w, h
	uv:       [4]f32, // u0, v0, u1, v1; u0 > u1 or v0 > v1 mirrors
	radii:    [4]f32, // top left, top right, bottom right, bottom left; capped at half the shorter side
	clip:     prim.Clip, // stays put on the screen when the picture rotates
	opacity:  f32, // clamped to [0, 1]
	rotation: f32, // radians, clockwise on screen (y points down)
	pivot:    [2]f32, // the screen point the picture rotates around
}

// Image_Source names a texture. A new texture or view under the same key needs a new
// version; the cache does not look at the view when key and version match.
// Changing only the texture's pixels does not.
Image_Source :: struct {
	key:     u64,
	version: u32,
	view:    contract.Gpu_TextureView,
}

// Image_Instance is the GPU record; image.wgsl has the same struct.
Image_Instance :: struct #align (16) {
	rect:        [4]f32,
	uv:          [4]f32,
	radii:       [4]f32,
	clip_rect:   [4]f32,
	screen_size: [2]f32,
	clip_radius: f32,
	opacity:     f32,
	pivot:       [2]f32,
	rotation:    f32,
	_pad:        f32,
}
#assert(size_of(Image_Instance) == 96)
#assert(align_of(Image_Instance) == 16)
#assert(offset_of(Image_Instance, rect) == 0)
#assert(offset_of(Image_Instance, uv) == 16)
#assert(offset_of(Image_Instance, radii) == 32)
#assert(offset_of(Image_Instance, clip_rect) == 48)
#assert(offset_of(Image_Instance, screen_size) == 64)
#assert(offset_of(Image_Instance, clip_radius) == 72)
#assert(offset_of(Image_Instance, opacity) == 76)
#assert(offset_of(Image_Instance, pivot) == 80)
#assert(offset_of(Image_Instance, rotation) == 88)
#assert(offset_of(Image_Instance, _pad) == 92)

// Cache_Entry is free when group is nil.
@(private)
Cache_Entry :: struct {
	key:       u64,
	version:   u32,
	group:     contract.Gpu_BindGroup,
	last_used: u64, // Image_Pipeline.clock at the last push
}

Image_Pipeline :: struct {
	device:         contract.Gpu_Device,
	queue:          contract.Gpu_Queue,
	shader:         contract.Gpu_ShaderModule,
	pipeline:       contract.Gpu_RenderPipeline,
	buffer_layout:  contract.Gpu_BindGroupLayout,
	texture_layout: contract.Gpu_BindGroupLayout,
	sampler:        contract.Gpu_Sampler,
	instance_buf:   contract.Gpu_Buffer,
	buffer_group:   contract.Gpu_BindGroup,
	screen_size:    [2]f32,
	instances:      []Image_Instance,
	groups:         []contract.Gpu_BindGroup, // of each instance; owned by cache
	count:          int,
	uploaded:       int, // instances the GPU buffer holds
	cache:          []Cache_Entry,
	clock:          u64, // goes up by one per cache use
	frame_start:    u64, // clock at image_begin: entries used later are in this frame
	allocator:      runtime.Allocator,
	available:      bool,
}

image_pipeline_init :: proc(
	p: ^Image_Pipeline,
	device: contract.Gpu_Device,
	queue: contract.Gpu_Queue,
	format: contract.Gpu_Format,
	cfg: Image_Config = {},
	allocator := context.allocator,
) -> bool {
	if p == nil || rawptr(device) == nil || rawptr(queue) == nil do return false
	if cfg.max_instances < 0 || cfg.cache_capacity < 0 do return false

	max_inst := cfg.max_instances if cfg.max_instances > 0 else DEFAULT_MAX_IMAGE_INSTANCES
	cache_cap := cfg.cache_capacity if cfg.cache_capacity > 0 else DEFAULT_IMAGE_CACHE_CAPACITY

	p^ = {}
	p.device = device
	p.queue = queue
	p.allocator = allocator
	if !_create_resources(p, format, max_inst, cache_cap) {
		image_pipeline_destroy(p)
		return false
	}
	p.available = true
	return true
}

@(private)
_create_resources :: proc(p: ^Image_Pipeline, format: contract.Gpu_Format, max_inst, cache_cap: int) -> bool {
	alloc_err: runtime.Allocator_Error
	p.instances, alloc_err = make([]Image_Instance, max_inst, p.allocator)
	if alloc_err != nil do return false
	p.groups, alloc_err = make([]contract.Gpu_BindGroup, max_inst, p.allocator)
	if alloc_err != nil do return false
	p.cache, alloc_err = make([]Cache_Entry, cache_cap, p.allocator)
	if alloc_err != nil do return false

	p.shader = contract.create_shader_module(p.device, IMAGE_WGSL)
	if rawptr(p.shader) == nil do return false

	p.pipeline = contract.create_render_pipeline(
		p.device,
		p.shader,
		"vs_main",
		p.shader,
		"fs_main",
		nil, // the vertex shader makes the corners from the vertex index
		format,
		.Premultiplied,
		.Triangle_List,
	)
	if rawptr(p.pipeline) == nil do return false

	// The pipeline's layout is made from the shader, so only its own group layouts fit it.
	p.buffer_layout = contract.pipeline_get_bind_group_layout(p.pipeline, INSTANCE_GROUP)
	if rawptr(p.buffer_layout) == nil do return false
	p.texture_layout = contract.pipeline_get_bind_group_layout(p.pipeline, TEXTURE_GROUP)
	if rawptr(p.texture_layout) == nil do return false

	p.sampler = contract.create_sampler(p.device)
	if rawptr(p.sampler) == nil do return false

	buf_size := u64(len(p.instances) * size_of(Image_Instance))
	p.instance_buf = contract.create_buffer(p.device, buf_size, .Storage | .Copy_Dst, false)
	if rawptr(p.instance_buf) == nil do return false

	entries := [?]contract.Gpu_Bind_Entry{
		{binding = 0, buffer = p.instance_buf, size = buf_size, entry_type = .Buffer},
	}
	p.buffer_group = contract.create_bind_group(p.device, p.buffer_layout, entries[:])
	return rawptr(p.buffer_group) != nil
}

// image_pipeline_destroy also takes a pipeline that was never, or only partly, made.
image_pipeline_destroy :: proc(p: ^Image_Pipeline) {
	if p == nil do return

	for &e in p.cache do _cache_free(&e)
	if rawptr(p.buffer_group) != nil do contract.destroy_bind_group(p.buffer_group)
	if rawptr(p.instance_buf) != nil do contract.destroy_buffer(p.instance_buf)
	if rawptr(p.sampler) != nil do contract.destroy_sampler(p.sampler)
	if rawptr(p.texture_layout) != nil do contract.destroy_bind_group_layout(p.texture_layout)
	if rawptr(p.buffer_layout) != nil do contract.destroy_bind_group_layout(p.buffer_layout)
	if rawptr(p.pipeline) != nil do contract.destroy_render_pipeline(p.pipeline)
	if rawptr(p.shader) != nil do contract.destroy_shader_module(p.shader)
	delete(p.cache, p.allocator)
	delete(p.groups, p.allocator)
	delete(p.instances, p.allocator)
	p^ = {}
}

// image_begin starts a frame on a target of screen_size pixels. The last frame's pass must
// have ended: its bind groups may be destroyed from here on.
image_begin :: proc(p: ^Image_Pipeline, screen_size: [2]f32) {
	if p == nil do return
	p.screen_size = screen_size
	p.count = 0
	p.uploaded = 0
	p.frame_start = p.clock
}

// image_push adds a picture to the frame; on an error the frame is unchanged.
// Full: no instance left, or this frame already shows len(p.cache) different pictures.
image_push :: proc(p: ^Image_Pipeline, source: Image_Source, img: Image) -> prim.Push_Error {
	if p == nil do return .Invalid_Args
	if !p.available do return .Backend_Unavailable
	if rawptr(source.view) == nil || !_image_valid(img) || !_size_valid(p.screen_size) do return .Invalid_Args
	if p.count >= len(p.instances) do return .Full

	group := _cache_acquire(p, source) or_return

	max_radius := min(img.rect[2], img.rect[3]) * 0.5
	radii := img.radii
	for &r in radii do r = min(r, max_radius)

	p.instances[p.count] = {
		rect        = img.rect,
		uv          = img.uv,
		radii       = radii,
		clip_rect   = img.clip.rect,
		screen_size = p.screen_size,
		clip_radius = min(img.clip.radius, max(min(img.clip.rect[2], img.clip.rect[3]) * 0.5, 0)),
		opacity     = clamp(img.opacity, 0, 1),
		pivot       = img.pivot,
		rotation    = img.rotation,
	}
	p.groups[p.count] = group
	p.count += 1
	return .None
}

// image_flush uploads what was pushed since the last flush.
image_flush :: proc(p: ^Image_Pipeline) {
	if p == nil || !p.available || p.uploaded >= p.count do return

	contract.write_buffer(
		p.queue,
		p.instance_buf,
		u64(p.uploaded * size_of(Image_Instance)),
		&p.instances[p.uploaded],
		u64((p.count - p.uploaded) * size_of(Image_Instance)),
	)
	p.uploaded = p.count
}

// image_draw draws count pictures from first on, in push order. It draws nothing and returns
// false when the pipeline or pass is missing, or image_flush has not uploaded the whole range.
image_draw :: proc(p: ^Image_Pipeline, pass: contract.Gpu_RenderPassEncoder, first, count: u32) -> bool {
	if p == nil || !p.available || rawptr(pass) == nil do return false
	end := u64(first) + u64(count)
	if end > u64(p.uploaded) do return false
	if count == 0 do return true

	contract.render_set_pipeline(pass, p.pipeline)
	contract.render_set_bind_group(pass, INSTANCE_GROUP, p.buffer_group)
	for at := first; u64(at) < end; {
		group := p.groups[at]
		run := u32(1)
		for u64(at + run) < end && p.groups[at + run] == group do run += 1
		contract.render_set_bind_group(pass, TEXTURE_GROUP, group)
		contract.render_draw_range(pass, VERTICES_PER_IMAGE, run, 0, at)
		at += run
	}
	return true
}

// _cache_acquire gives the bind group of source, made on a miss. Least recently used goes
// first; groups of this frame stay, since pushed instances still point at them.
@(private)
_cache_acquire :: proc(p: ^Image_Pipeline, source: Image_Source) -> (group: contract.Gpu_BindGroup, err: prim.Push_Error) {
	hit, slot: ^Cache_Entry
	for &e in p.cache {
		in_frame := e.last_used > p.frame_start
		if rawptr(e.group) != nil && e.key == source.key {
			if e.version == source.version {
				hit = &e
				continue
			}
			if !in_frame do _cache_free(&e) // replaced by another version
		}
		// A free entry has last_used 0, so it goes before any used one.
		if !in_frame && (slot == nil || e.last_used < slot.last_used) do slot = &e
	}

	if hit == nil {
		if slot == nil do return nil, .Full
		entries := [?]contract.Gpu_Bind_Entry{
			{binding = 0, view = source.view, entry_type = .Texture_View},
			{binding = 1, sampler = p.sampler, entry_type = .Sampler},
		}
		made := contract.create_bind_group(p.device, p.texture_layout, entries[:])
		if rawptr(made) == nil do return nil, .Backend_Unavailable
		_cache_free(slot)
		slot^ = {key = source.key, version = source.version, group = made}
		hit = slot
	}
	p.clock += 1
	hit.last_used = p.clock
	return hit.group, .None
}

@(private)
_cache_free :: proc(e: ^Cache_Entry) {
	if rawptr(e.group) != nil do contract.destroy_bind_group(e.group)
	e^ = {}
}

@(private)
_image_valid :: proc "contextless" (img: Image) -> bool {
	if !_finite(img.rect) || !_finite(img.uv) || !_finite(img.radii) || !_finite(img.clip.rect) do return false
	if !_finite([4]f32{img.opacity, img.clip.radius, 0, 0}) do return false
	if !_finite([4]f32{img.rotation, img.pivot.x, img.pivot.y, 0}) do return false
	if !_size_valid({img.rect[2], img.rect[3]}) || img.clip.radius < 0 do return false
	for r in img.radii do if r < 0 do return false
	return true
}

@(private)
_size_valid :: proc "contextless" (size: [2]f32) -> bool {
	return size.x > 0 && size.y > 0 && _finite([4]f32{size.x, size.y, 0, 0})
}

@(private)
_finite :: proc "contextless" (v: [4]f32) -> bool {
	for c in v do if math.is_nan(c) || math.is_inf(c) do return false
	return true
}
