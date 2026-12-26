package sprite

// Text and emoji: instanced glyph quads from two atlases, blended premultiplied.
//
// One frame: sprite_begin, sprite_push_text for each line, sprite_flush, then
// sprite_draw for each returned range, in paint order. Submit the frame's
// commands before the next sprite_begin: atlas uploads go to the queue at push
// time and land before that submit.
//
// Invariants:
// - sprite_push_text appends every glyph of the line or none, and says why.
// - An atlas is reset only while no instance of the frame points into it. When
//   it fills up later in the frame, the push returns .Full and the next
//   sprite_begin resets it.
// - An unscaled, unrotated glyph lands on whole pixels (its quarter-pixel x offset is in
//   the bitmap), so the sampler returns FreeType's coverage unchanged.
// - Zero heap allocations after sprite_init when no glyph needs a new OS face.

import "base:runtime"
import "core:math"
import contract "../../backend"
import tc "../../../text/core"
import "../prim"

SPRITE_WGSL :: #load("sprite.wgsl", string)

DEFAULT_MAX_MONO  :: 8192
DEFAULT_MAX_COLOR :: 1024

@(private)
SUBPIXEL_BINS :: 4 // text/core rasterizes at quarter-pixel offsets (glyph_raster)

// Sprite_Instance matches struct Sprite in sprite.wgsl.
Sprite_Instance :: struct #align (16) {
	rect:        [4]f32, // x, y, w, h in physical pixels
	uv:          [4]f32, // x, y, w, h in atlas texels
	color:       prim.Color_Premul,
	clip_rect:   [4]f32,
	clip_radius: f32,
	// Turns the glyph, but not the clip, around a point on the screen.
	rotation:    f32,    // radians, clockwise; 0 = none, pivot is then unused
	pivot:       [2]f32, // physical pixels, y down
}
#assert(size_of(Sprite_Instance) == 80)
#assert(align_of(Sprite_Instance) == 16)
#assert(offset_of(Sprite_Instance, rect) == 0)
#assert(offset_of(Sprite_Instance, uv) == 16)
#assert(offset_of(Sprite_Instance, color) == 32)
#assert(offset_of(Sprite_Instance, clip_rect) == 48)
#assert(offset_of(Sprite_Instance, clip_radius) == 64)
#assert(offset_of(Sprite_Instance, rotation) == 68)
#assert(offset_of(Sprite_Instance, pivot) == 72)

@(private)
Sprite_Globals :: struct #align (16) {
	screen_size: [2]f32,
	_pad:        [2]f32,
}
#assert(size_of(Sprite_Globals) == 16)

Sprite_Config :: struct {
	max_mono:   int, // 0 uses DEFAULT_MAX_MONO: glyphs per frame
	max_color:  int, // 0 uses DEFAULT_MAX_COLOR
	atlas_size: int, // 0 uses DEFAULT_ATLAS_SIZE: side of each atlas in texels
	max_glyphs: int, // 0 uses DEFAULT_MAX_GLYPHS: distinct glyphs per atlas
}

Sprite_Init_Error :: enum u8 {
	None,
	Invalid_Args,
	Backend_Unavailable, // no device, or no driver has bound the backend procs
	Out_Of_Memory,
	Gpu_Object_Failed,
}

// Sprite_Range is what one push added; pass it to sprite_draw.
Sprite_Range :: struct {
	first: [Atlas_Kind]u32,
	count: [Atlas_Kind]u32,
}

// Sprite_Stats counts since sprite_begin.
Sprite_Stats :: struct {
	missing_graphemes:       int, // drawn as .notdef: no face covers them
	over_capacity_graphemes: int, // of missing: the face table is full
	last_text_error:         tc.Error, // the text/core error behind the last .Full or .Invalid_Args, if any
}

@(private)
Sprite_Batch :: struct {
	atlas:         Glyph_Atlas,
	reset_pending: bool,
	instances:     []Sprite_Instance,
	count:         int,
	pipeline:      contract.Gpu_RenderPipeline,
	layout:        contract.Gpu_BindGroupLayout,
	buffer:        contract.Gpu_Buffer,
	bind_group:    contract.Gpu_BindGroup,
}

Sprite_Pipeline :: struct {
	device:    contract.Gpu_Device,
	queue:     contract.Gpu_Queue,
	shaper:    ^Text_Shaper, // borrowed; must outlive the pipeline
	module:    contract.Gpu_ShaderModule,
	sampler:   contract.Gpu_Sampler,
	globals:   contract.Gpu_Buffer,
	batches:   [Atlas_Kind]Sprite_Batch,
	staging:   []u8,
	screen:    [2]f32,
	stats:     Sprite_Stats,
	allocator: runtime.Allocator,
	available: bool,
}

@(rodata, private)
FRAGMENT_ENTRY := [Atlas_Kind]string{
	.Mono  = "fs_mono",
	.Color = "fs_color",
}

// sprite_init creates the GPU objects and every buffer the pipeline will use.
// After an error p is empty and holds nothing.
@(require_results)
sprite_init :: proc(
	p: ^Sprite_Pipeline,
	shaper: ^Text_Shaper,
	device: contract.Gpu_Device,
	queue: contract.Gpu_Queue,
	format: contract.Gpu_Format,
	cfg: Sprite_Config = {},
	allocator := context.allocator,
) -> Sprite_Init_Error {
	if p == nil do return .Invalid_Args
	p^ = {}
	if shaper == nil || !shaper.ready || format == .Undefined do return .Invalid_Args
	if cfg.max_mono < 0 || cfg.max_color < 0 || cfg.atlas_size < 0 || cfg.max_glyphs < 0 do return .Invalid_Args
	atlas_size := cfg.atlas_size if cfg.atlas_size > 0 else DEFAULT_ATLAS_SIZE
	if atlas_size <= 2 * ATLAS_PAD || atlas_size > MAX_ATLAS_SIZE do return .Invalid_Args
	if rawptr(device) == nil || rawptr(queue) == nil || !_backend_bound() do return .Backend_Unavailable

	p.device = device
	p.queue = queue
	p.shaper = shaper
	p.allocator = allocator
	if err := _create_objects(p, format, cfg, atlas_size); err != .None {
		sprite_destroy(p)
		return err
	}
	p.available = true
	return .None
}

@(private = "file")
_backend_bound :: proc() -> bool {
	return contract.create_shader_module != nil &&
		contract.destroy_shader_module != nil &&
		contract.create_render_pipeline != nil &&
		contract.destroy_render_pipeline != nil &&
		contract.pipeline_get_bind_group_layout != nil &&
		contract.destroy_bind_group_layout != nil &&
		contract.create_bind_group != nil &&
		contract.destroy_bind_group != nil &&
		contract.create_sampler != nil &&
		contract.destroy_sampler != nil &&
		contract.create_buffer != nil &&
		contract.destroy_buffer != nil &&
		contract.write_buffer != nil &&
		contract.create_texture != nil &&
		contract.destroy_texture != nil &&
		contract.create_texture_view != nil &&
		contract.destroy_texture_view != nil &&
		contract.write_texture_region != nil &&
		contract.render_set_pipeline != nil &&
		contract.render_set_bind_group != nil &&
		contract.render_draw_range != nil
}

@(private = "file")
_create_objects :: proc(p: ^Sprite_Pipeline, format: contract.Gpu_Format, cfg: Sprite_Config, atlas_size: int) -> Sprite_Init_Error {
	alloc_err: runtime.Allocator_Error
	cell_extent := min(atlas_size, MAX_CELL_EXTENT)
	p.staging, alloc_err = make([]u8, cell_extent * cell_extent * ATLAS_TEXEL_BYTES[.Color], p.allocator)
	if alloc_err != nil do return .Out_Of_Memory

	p.module = contract.create_shader_module(p.device, SPRITE_WGSL)
	if rawptr(p.module) == nil do return .Gpu_Object_Failed
	p.sampler = contract.create_sampler(p.device)
	if rawptr(p.sampler) == nil do return .Gpu_Object_Failed
	p.globals = contract.create_buffer(p.device, size_of(Sprite_Globals), .Uniform | .Copy_Dst, false)
	if rawptr(p.globals) == nil do return .Gpu_Object_Failed

	capacity := [Atlas_Kind]int{
		.Mono  = cfg.max_mono if cfg.max_mono > 0 else DEFAULT_MAX_MONO,
		.Color = cfg.max_color if cfg.max_color > 0 else DEFAULT_MAX_COLOR,
	}
	max_glyphs := cfg.max_glyphs if cfg.max_glyphs > 0 else DEFAULT_MAX_GLYPHS
	for &b, kind in p.batches {
		_atlas_init(&b.atlas, kind, p.device, atlas_size, max_glyphs, p.allocator) or_return
		_batch_init(p, &b, FRAGMENT_ENTRY[kind], format, capacity[kind]) or_return
	}
	return .None
}

@(private = "file")
_batch_init :: proc(p: ^Sprite_Pipeline, b: ^Sprite_Batch, fragment: string, format: contract.Gpu_Format, capacity: int) -> Sprite_Init_Error {
	alloc_err: runtime.Allocator_Error
	b.instances, alloc_err = make([]Sprite_Instance, capacity, p.allocator)
	if alloc_err != nil do return .Out_Of_Memory

	b.pipeline = contract.create_render_pipeline(
		p.device, p.module, "vs_main", p.module, fragment, nil, format, .Premultiplied, .Triangle_List,
	)
	if rawptr(b.pipeline) == nil do return .Gpu_Object_Failed
	b.layout = contract.pipeline_get_bind_group_layout(b.pipeline, 0)
	if rawptr(b.layout) == nil do return .Gpu_Object_Failed

	bytes := u64(capacity * size_of(Sprite_Instance))
	b.buffer = contract.create_buffer(p.device, bytes, .Storage | .Copy_Dst, false)
	if rawptr(b.buffer) == nil do return .Gpu_Object_Failed

	entries := [?]contract.Gpu_Bind_Entry{
		{binding = 0, buffer = b.buffer, size = bytes, entry_type = .Buffer},
		{binding = 1, buffer = p.globals, size = size_of(Sprite_Globals), entry_type = .Buffer},
		{binding = 2, view = b.atlas.view, entry_type = .Texture_View},
		{binding = 3, sampler = p.sampler, entry_type = .Sampler},
	}
	b.bind_group = contract.create_bind_group(p.device, b.layout, entries[:])
	if rawptr(b.bind_group) == nil do return .Gpu_Object_Failed
	return .None
}

sprite_destroy :: proc(p: ^Sprite_Pipeline) {
	if p == nil do return
	for &b in p.batches {
		if rawptr(b.bind_group) != nil do contract.destroy_bind_group(b.bind_group)
		if rawptr(b.buffer) != nil do contract.destroy_buffer(b.buffer)
		if rawptr(b.layout) != nil do contract.destroy_bind_group_layout(b.layout)
		if rawptr(b.pipeline) != nil do contract.destroy_render_pipeline(b.pipeline)
		delete(b.instances, p.allocator)
		_atlas_destroy(&b.atlas)
	}
	if rawptr(p.globals) != nil do contract.destroy_buffer(p.globals)
	if rawptr(p.sampler) != nil do contract.destroy_sampler(p.sampler)
	if rawptr(p.module) != nil do contract.destroy_shader_module(p.module)
	delete(p.staging, p.allocator)
	p^ = {}
}

// sprite_begin starts a frame of screen_w x screen_h physical pixels.
@(require_results)
sprite_begin :: proc(p: ^Sprite_Pipeline, screen_w, screen_h: f32) -> prim.Push_Error {
	if p == nil || !p.available do return .Backend_Unavailable
	if !_finite_positive(screen_w) || !_finite_positive(screen_h) do return .Invalid_Args
	p.screen = {screen_w, screen_h}
	p.stats = {}
	for &b in p.batches {
		b.count = 0
		if b.reset_pending {
			_atlas_reset(&b.atlas)
			b.reset_pending = false
		}
	}
	return .None
}

// sprite_push_text appends one line of text whose first pen position is pos (x,
// baseline y) in physical pixels. The line is the run text_measure and
// text_carets report for the same style. rotation turns the laid-out line around
// pivot (radians, clockwise; physical pixels, y down); clip stays unrotated. On an
// error nothing was appended:
//   .Full          the instance buffer, the atlas or the longest line is
//                  exceeded; an atlas filled by this frame is reset by the next
//                  sprite_begin
//   .Invalid_Args  a value is not finite, a size is not positive, text/core
//                  rejected the font or the glyph, or one glyph is larger than
//                  an atlas cell may be (MAX_CELL_EXTENT, or the atlas side)
@(require_results)
sprite_push_text :: proc(
	p: ^Sprite_Pipeline,
	text: string,
	style: Text_Style,
	pos: [2]f32,
	color: prim.Color_Premul,
	clip: prim.Clip = prim.CLIP_NONE,
	rotation: f32 = 0,
	pivot: [2]f32 = {},
) -> (range: Sprite_Range, err: prim.Push_Error) {
	if p == nil || !p.available do return {}, .Backend_Unavailable
	if !_finite(pos.x, pos.y) || !_finite(color.r, color.g, color.b, color.a) do return {}, .Invalid_Args
	if !_finite(clip.rect.x, clip.rect.y, clip.rect.z, clip.rect.w) || !_finite(clip.radius) do return {}, .Invalid_Args
	if !_finite(rotation, pivot.x, pivot.y) do return {}, .Invalid_Args

	run, shape_err := text_shape(p.shaper, text, style)
	if shape_err != .None do return {}, _push_error(p, shape_err)

	for &b, kind in p.batches do range.first[kind] = u32(b.count)

	// An atlas that fills up while the frame has nothing in it is reset, and the
	// line starts over. That can happen once per atlas; a second time means the
	// line alone does not fit.
	was_reset: [Atlas_Kind]bool
	for {
		full, push_err := _push_run(p, run, style, pos, color, clip, rotation, pivot)
		if push_err == .None do break
		for &b, kind in p.batches do b.count = int(range.first[kind])
		kind, atlas_full := full.?
		if !atlas_full do return {}, push_err
		b := &p.batches[kind]
		if b.count > 0 || was_reset[kind] {
			b.reset_pending = true
			return {}, push_err
		}
		_atlas_reset(&b.atlas)
		was_reset[kind] = true
	}

	for &b, kind in p.batches do range.count[kind] = u32(b.count) - range.first[kind]
	p.stats.missing_graphemes += run.missing_graphemes
	p.stats.over_capacity_graphemes += run.over_capacity_graphemes
	return range, .None
}

// _push_run appends run's glyphs. On an error some may already be appended (the
// caller takes them back); full names the atlas that had no room.
@(private = "file")
_push_run :: proc(
	p: ^Sprite_Pipeline,
	run: Text_Run,
	style: Text_Style,
	pos: [2]f32,
	color: prim.Color_Premul,
	clip: prim.Clip,
	rotation: f32,
	pivot: [2]f32,
) -> (full: Maybe(Atlas_Kind), err: prim.Push_Error) {
	core_style := _core_style(p.shaper, style.weight, style.size_px * style.density)
	baseline := math.round(pos.y)
	for g in run.glyphs {
		pen_x := pos.x + g.x
		cell_x, bin := _snap_x(pen_x)
		if tc.face_is_color(&p.shaper.lib, g.face) {
			// Bitmap strikes have no subpixel versions: one entry, whole pixels.
			cell_x, bin = math.round(pen_x), 0
		}

		entry, kind := _glyph_entry(p, g, core_style, style.weight, bin, &full) or_return
		if entry.w == 0 do continue

		b := &p.batches[kind]
		if b.count >= len(b.instances) do return nil, .Full
		k := entry.scale
		x, y := cell_x, baseline - math.round(g.y)
		if k != 1 {
			// Resampled in the shader, so whole pixels gain nothing.
			x, y = pen_x, baseline - g.y
		}
		b.instances[b.count] = {
			rect        = {x + f32(entry.left) * k, y - f32(entry.top) * k, f32(entry.w) * k, f32(entry.h) * k},
			uv          = {f32(entry.x), f32(entry.y), f32(entry.w), f32(entry.h)},
			color       = color,
			clip_rect   = clip.rect,
			clip_radius = clip.radius,
			rotation    = rotation,
			pivot       = pivot,
		}
		b.count += 1
	}
	return nil, .None
}

// _snap_x splits x into a whole pixel and the nearest quarter-pixel bin.
@(private)
_snap_x :: proc "contextless" (x: f32) -> (pixel: f32, bin: u8) {
	cell := math.floor(x)
	quarter := int(math.floor((x - cell) * SUBPIXEL_BINS + 0.5))
	if quarter == SUBPIXEL_BINS do return cell + 1, 0
	return cell, u8(quarter)
}

@(private = "file")
_glyph_entry :: proc(
	p: ^Sprite_Pipeline,
	g: tc.Glyph,
	core_style: tc.Style,
	weight: Font_Weight,
	bin: u8,
	full: ^Maybe(Atlas_Kind),
) -> (entry: Glyph_Entry, kind: Atlas_Kind, err: prim.Push_Error) {
	key := Glyph_Key{
		face      = g.face,
		glyph_id  = g.glyph_id,
		size_bits = transmute(u32)core_style.size_px,
		weight    = weight if len(core_style.variations) > 0 else .Regular,
		subpixel  = bin,
	}
	for &b, k in p.batches {
		if e, found := b.atlas.glyphs[key]; found do return e, k, .None
	}

	bmp, raster_err := tc.glyph_raster(&p.shaper.lib, g, core_style, f32(bin) / SUBPIXEL_BINS)
	if raster_err != .None {
		// Capacity here is text/core's bitmap arena, which holds any glyph that
		// fits a cell: the glyph is too large, not the frame too full.
		push_err := _push_error(p, raster_err)
		return {}, .Mono, .Invalid_Args if raster_err == .Capacity else push_err
	}
	switch bmp.format {
	case .Gray8:               kind = .Mono
	case .BGRA8_Premultiplied: kind = .Color
	}

	atlas_err: Atlas_Error
	entry, atlas_err = _atlas_insert(&p.batches[kind].atlas, p.queue, p.staging, key, bmp)
	switch atlas_err {
	case .None:
	case .Full:
		full^ = kind
		return {}, kind, .Full
	case .Too_Large:
		return {}, kind, .Invalid_Args
	}
	return entry, kind, .None
}

@(private = "file")
_push_error :: proc(p: ^Sprite_Pipeline, err: tc.Error) -> prim.Push_Error {
	p.stats.last_text_error = err
	switch err {
	case .None:
		return .None
	case .Capacity:
		return .Full
	case .Invalid_Argument, .Init_Failed, .File_Not_Found, .Invalid_Font, .Unsupported:
	}
	return .Invalid_Args
}

@(private = "file")
_finite :: proc "contextless" (values: ..f32) -> bool {
	for v in values {
		if math.is_nan(v) || math.is_inf(v) do return false
	}
	return true
}

// sprite_flush uploads the frame's instances. Call it once, after the last push.
sprite_flush :: proc(p: ^Sprite_Pipeline) {
	if p == nil || !p.available do return
	globals := Sprite_Globals{screen_size = p.screen}
	contract.write_buffer(p.queue, p.globals, 0, &globals, size_of(globals))
	for &b in p.batches {
		if b.count == 0 do continue
		contract.write_buffer(p.queue, b.buffer, 0, raw_data(b.instances), u64(b.count * size_of(Sprite_Instance)))
	}
}

// sprite_draw draws a pushed range into pass; sprite_flush must have run.
sprite_draw :: proc(p: ^Sprite_Pipeline, pass: contract.Gpu_RenderPassEncoder, range: Sprite_Range) {
	if p == nil || !p.available || rawptr(pass) == nil do return
	for &b, kind in p.batches {
		if range.count[kind] == 0 do continue
		contract.render_set_pipeline(pass, b.pipeline)
		contract.render_set_bind_group(pass, 0, b.bind_group)
		contract.render_draw_range(pass, 6, range.count[kind], 0, range.first[kind])
	}
}
