package cmd

// Gui_Renderer draws a gui command list ([]gui.Cmd) with the typed pipelines in quad/,
// shadow/, image/ and sprite/.
//
// A frame is: gui_renderer_set_target when size or density changed, then one
// gui_renderer_encode per submit. The GPU sees only the last upload before a submit, so two
// encodes in one submit would both draw the second one's data.
//
// Invariants:
// - Commands paint in list order; neighbours of one kind share a run.
// - gui works in logical pixels, everything behind this file in physical ones; the factor is
//   Gui_Renderer.density.
// - The measure and carets procs use the shaper, run cache and density that draw the glyphs.
//   After a density change the gui must lay out again before the next encode.
// - A command that cannot be drawn is left out, the rest of the frame is drawn, and encode
//   returns the first error (Gui_Renderer.stats says which command and how many).
// - After init nothing here allocates; see sprite/ for the OS fallback face exception.

import "base:runtime"
import "core:math"

import contract "../backend"
import "../../gui"
import tc "../../text/core"
import cmd_image "image"
import "prim"
import "quad"
import "shadow"
import "sprite"

DEFAULT_MAX_GUI_RUNS :: 2048
GUI_CLIP_DEPTH :: 64

// NO_COMMAND is Gui_Encode_Stats.first_failed when no command caused the first error.
NO_COMMAND :: -1

Gui_Renderer_Config :: struct {
	quads:    quad.Quad_Config,
	shadows:  shadow.Shadow_Config,
	images:   cmd_image.Image_Config,
	sprites:  sprite.Sprite_Config,
	shaper:   sprite.Shaper_Config,
	fonts:    sprite.Font_Set,
	max_runs: int, // 0 uses DEFAULT_MAX_GUI_RUNS
}

Gui_Renderer_Error :: enum u8 {
	None,
	Invalid_Args,
	Out_Of_Memory,
	Quad_Failed,
	Shadow_Failed,
	Image_Failed,
}

Gui_Init_Error :: union #shared_nil {
	Gui_Renderer_Error,
	tc.Error, // fonts or shaper
	sprite.Sprite_Init_Error,
}

// Image_Resolve_Proc returns the premultiplied texture of an image, nil when there is none.
// It is called before the pass begins, because the bind group is made then. The view must
// stay valid until the encoded commands are submitted, and a new view needs a new version.
Image_Resolve_Proc :: #type proc(user: rawptr, image: gui.Image_Ref) -> contract.Gpu_TextureView

// Custom_Draw is one gui Custom command in physical pixels.
Custom_Draw :: struct {
	custom:      u64,
	rect:        [4]f32, // x, y, w, h
	radius:      f32,
	opacity:     f32,
	clip:        prim.Clip,
	screen_size: [2]f32,
	density:     f32,
}

// Custom_Draw_Proc draws host content into the open pass. It may set any pipeline and bind
// group, but must leave viewport and scissor as it found them. An error it returns is
// reported by gui_renderer_encode.
Custom_Draw_Proc :: #type proc(user: rawptr, pass: contract.Gpu_RenderPassEncoder, draw: Custom_Draw) -> prim.Push_Error

// Gui_Host is what the host provides for Image and Custom commands. A command whose proc is
// nil is an error.
Gui_Host :: struct {
	user:          rawptr,
	resolve_image: Image_Resolve_Proc,
	draw_custom:   Custom_Draw_Proc,
}

Gui_Run_Kind :: enum u8 {
	Quad,
	Shadow,
	Image,
	Sprite,
	Custom,
}

// Gui_Run is a stretch of the frame that one pipeline, or the host, draws.
Gui_Run :: struct {
	kind:   Gui_Run_Kind,
	first:  u32, // Quad, Shadow, Image: first instance; Custom: index of the command
	count:  u32,
	glyphs: sprite.Sprite_Range, // Sprite only
	clip:   prim.Clip, // Custom only
}

// Gui_Encode_Stats describes the last gui_renderer_encode.
Gui_Encode_Stats :: struct {
	errors:       int,
	first_error:  prim.Push_Error,
	first_failed: int, // index of the command behind first_error, or NO_COMMAND
}

// Clip_Stack holds the intersection of all open clips at each level. An entry without a size
// hides everything; it must not reach a pipeline, where such a clip means "no clip".
@(private)
Clip_Stack :: struct {
	entries:    [GUI_CLIP_DEPTH]prim.Clip,
	depth:      int,
	overflowed: int, // open clips beyond the entries; content under them is hidden
}

// A Gui_Renderer must not move after init: the sprite pipeline points to its shaper.
Gui_Renderer :: struct {
	shaper:       sprite.Text_Shaper,
	quads:        quad.Quad_Pipeline,
	shadows:      shadow.Shadow_Pipeline,
	images:       cmd_image.Image_Pipeline,
	sprites:      sprite.Sprite_Pipeline,
	runs:         []Gui_Run,
	run_count:    int,
	clips:        Clip_Stack,
	screen:       [2]f32, // physical pixels
	density:      f32, // physical pixels per logical one; 0 until gui_renderer_set_target
	stats:        Gui_Encode_Stats,
	layout_error: tc.Error, // first failed measure or carets call; the next encode reports it
	allocator:    runtime.Allocator,
	available:    bool,
}

@(rodata, private = "file")
SPRITE_WEIGHT := [gui.Font_Weight]sprite.Font_Weight{
	.Regular   = .Regular,
	.Medium    = .Medium,
	.Semi_Bold = .Semi_Bold,
	.Bold      = .Bold,
}

// gui_renderer_init overwrites r: destroy a live renderer first. After an error r holds nothing.
@(require_results)
gui_renderer_init :: proc(
	r: ^Gui_Renderer,
	device: contract.Gpu_Device,
	queue: contract.Gpu_Queue,
	format: contract.Gpu_Format,
	cfg: Gui_Renderer_Config,
	allocator := context.allocator,
) -> Gui_Init_Error {
	if r == nil do return Gui_Renderer_Error.Invalid_Args
	r^ = {}
	if rawptr(device) == nil || rawptr(queue) == nil || format == .Undefined || cfg.max_runs < 0 {
		return Gui_Renderer_Error.Invalid_Args
	}
	r.allocator = allocator
	if err := _gui_create(r, device, queue, format, cfg); err != nil {
		gui_renderer_destroy(r)
		return err
	}
	r.available = true
	return nil
}

@(private = "file")
_gui_create :: proc(
	r: ^Gui_Renderer,
	device: contract.Gpu_Device,
	queue: contract.Gpu_Queue,
	format: contract.Gpu_Format,
	cfg: Gui_Renderer_Config,
) -> Gui_Init_Error {
	alloc_err: runtime.Allocator_Error
	r.runs, alloc_err = make([]Gui_Run, cfg.max_runs if cfg.max_runs > 0 else DEFAULT_MAX_GUI_RUNS, r.allocator)
	if alloc_err != nil do return Gui_Renderer_Error.Out_Of_Memory

	if err := sprite.text_shaper_init(&r.shaper, cfg.fonts, cfg.shaper, r.allocator); err != .None do return err
	if !quad.quad_pipeline_init(&r.quads, device, queue, format, cfg.quads, r.allocator) {
		return Gui_Renderer_Error.Quad_Failed
	}
	if !shadow.shadow_pipeline_init(&r.shadows, device, queue, format, cfg.shadows, r.allocator) {
		return Gui_Renderer_Error.Shadow_Failed
	}
	if !cmd_image.image_pipeline_init(&r.images, device, queue, format, cfg.images, r.allocator) {
		return Gui_Renderer_Error.Image_Failed
	}
	if err := sprite.sprite_init(&r.sprites, &r.shaper, device, queue, format, cfg.sprites, r.allocator); err != .None {
		return err
	}
	return nil
}

// gui_renderer_destroy also takes a renderer that was never, or only partly, made.
gui_renderer_destroy :: proc(r: ^Gui_Renderer) {
	if r == nil do return
	sprite.sprite_destroy(&r.sprites)
	cmd_image.image_pipeline_destroy(&r.images)
	shadow.shadow_pipeline_destroy(&r.shadows)
	quad.quad_pipeline_destroy(&r.quads)
	sprite.text_shaper_destroy(&r.shaper)
	delete(r.runs, r.allocator)
	r^ = {}
}

// gui_renderer_set_target sets the target's size in physical pixels and the number of
// physical pixels per logical one. Call it before the gui measures text for that target. On
// an error the old values stay.
@(require_results)
gui_renderer_set_target :: proc(r: ^Gui_Renderer, screen_size: [2]f32, density: f32) -> prim.Push_Error {
	if r == nil do return .Invalid_Args
	if !r.available do return .Backend_Unavailable
	if !_positive(screen_size.x) || !_positive(screen_size.y) || !_positive(density) do return .Invalid_Args
	r.screen = screen_size
	r.density = density
	return .None
}

// gui_renderer_encode records one pass that draws cmds into target. Call it at most once per
// submit. cmds is read only during the call.
@(require_results)
gui_renderer_encode :: proc(
	r: ^Gui_Renderer,
	encoder: contract.Gpu_CommandEncoder,
	cmds: []gui.Cmd,
	target: contract.Gpu_TextureView,
	host: Gui_Host = {},
	load_op: contract.Gpu_Load_Op = .Load,
	clear_color: [4]f64 = {},
) -> prim.Push_Error {
	if r == nil do return .Invalid_Args
	r.stats = {first_failed = NO_COMMAND}
	if !r.available do return _fail(r, NO_COMMAND, .Backend_Unavailable)
	if rawptr(encoder) == nil || rawptr(target) == nil || !_positive(r.density) {
		return _fail(r, NO_COMMAND, .Invalid_Args)
	}

	_fail(r, NO_COMMAND, _layout_push_error(r.layout_error))
	r.layout_error = .None

	if err := _begin_frame(r); err != .None do return _fail(r, NO_COMMAND, err)
	for &c, i in cmds do _fail(r, i, _encode_cmd(r, &c, i, host))
	// A cut-short list leaves clips open: its tail is missing.
	if r.clips.depth > 0 || r.clips.overflowed > 0 do _fail(r, NO_COMMAND, .Invalid_Args)

	quad.quad_flush(&r.quads)
	shadow.shadow_flush(&r.shadows)
	cmd_image.image_flush(&r.images)
	sprite.sprite_flush(&r.sprites)

	pass := contract.begin_render_pass(encoder, target, clear_color, load_op)
	if rawptr(pass) == nil do return _fail(r, NO_COMMAND, .Backend_Unavailable)
	for run in r.runs[:r.run_count] {
		at := int(run.first) if run.kind == .Custom else NO_COMMAND
		_fail(r, at, _draw_run(r, pass, run, cmds, host))
	}
	contract.end_render_pass(pass)
	return r.stats.first_error
}

// _fail counts err, unless it is .None, and returns the frame's first error.
@(private = "file")
_fail :: proc(r: ^Gui_Renderer, at: int, err: prim.Push_Error) -> prim.Push_Error {
	if err == .None do return r.stats.first_error
	if r.stats.errors == 0 {
		r.stats.first_error = err
		r.stats.first_failed = at
	}
	r.stats.errors += 1
	return r.stats.first_error
}

@(private = "file")
_begin_frame :: proc(r: ^Gui_Renderer) -> prim.Push_Error {
	r.run_count = 0
	r.clips.depth = 0
	r.clips.overflowed = 0
	quad.quad_reset(&r.quads)
	shadow.shadow_pipeline_reset(&r.shadows)
	cmd_image.image_begin(&r.images, r.screen)
	return sprite.sprite_begin(&r.sprites, r.screen.x, r.screen.y)
}

@(private = "file")
_encode_cmd :: proc(r: ^Gui_Renderer, c: ^gui.Cmd, index: int, host: Gui_Host) -> prim.Push_Error {
	#partial switch c.kind {
	case .Clip_Push:
		return _clip_push(&r.clips, {rect = _physical_rect(r, c.rect), radius = c.radius * r.density})
	case .Clip_Pop:
		return _clip_pop(&r.clips)
	}

	clip, visible := _clip_current(&r.clips)
	if !visible do return .None
	if c.kind == .Text do return _encode_text(r, c, clip)
	// gui also emits commands for nodes without a size; they paint nothing.
	if c.rect.w == 0 || c.rect.h == 0 do return .None

	rect := _physical_rect(r, c.rect)
	radius := c.radius * r.density
	pivot := c.pivot * r.density
	switch c.kind {
	case .Rect:
		grad_mode: u32 = quad.GRADIENT_NONE
		switch c.gradient_dir {
		case .None:       grad_mode = quad.GRADIENT_NONE
		case .Vertical:   grad_mode = quad.GRADIENT_VERTICAL
		case .Horizontal: grad_mode = quad.GRADIENT_HORIZONTAL
		}
		return _encode_quad(r, {
			rect          = rect,
			radii         = radius,
			fill          = _premul(c.color, c.opacity),
			top_highlight = _premul(c.top_highlight, c.opacity),
			bottom_shade  = _premul(c.bottom_shade, c.opacity),
			clip          = clip,
			screen_size   = r.screen,
			pivot         = pivot,
			rotation      = c.rotation,
			gradient_mode = grad_mode,
			fill_end      = _premul(c.bg_end, c.opacity) if grad_mode != quad.GRADIENT_NONE else {},
		})
	case .Border:
		return _encode_quad(r, {
			rect         = rect,
			radii        = radius,
			border_color = _premul(c.color, c.opacity),
			border_width = c.border_width * r.density,
			border_dash  = c.border_dash * r.density,
			clip         = clip,
			screen_size  = r.screen,
			pivot        = pivot,
			rotation     = c.rotation,
		})
	case .Shadow:
		first := u32(r.shadows.instance_count)
		shadow.shadow_push(&r.shadows, {
			box      = rect,
			radius   = radius,
			offset   = c.shadow.offset * r.density,
			blur     = c.shadow.blur * r.density,
			spread   = c.shadow.spread * r.density,
			color    = _premul(c.color, c.opacity),
			clip     = clip,
			rotation = c.rotation,
			pivot    = pivot,
		}, r.screen) or_return
		return _append_run(r, {kind = .Shadow, first = first, count = 1})
	case .Image:
		if host.resolve_image == nil do return .Invalid_Args
		source := cmd_image.Image_Source{
			key     = c.image.key,
			version = c.image.version,
			view    = host.resolve_image(host.user, c.image),
		}
		first := u32(r.images.count)
		cmd_image.image_push(&r.images, source, {
			rect     = rect,
			uv       = c.image.uv,
			radii    = radius,
			clip     = clip,
			opacity  = c.opacity,
			rotation = c.rotation,
			pivot    = pivot,
		}) or_return
		return _append_run(r, {kind = .Image, first = first, count = 1})
	case .Custom:
		if host.draw_custom == nil do return .Invalid_Args
		return _append_run(r, {kind = .Custom, first = u32(index), count = 1, clip = clip})
	case .Text, .Clip_Push, .Clip_Pop:
		unreachable() // handled above
	}
	return .Invalid_Args // not a Cmd_Kind
}

@(private = "file")
_encode_quad :: proc(r: ^Gui_Renderer, q: quad.Quad_Instance) -> prim.Push_Error {
	first := u32(r.quads.instance_count)
	quad.quad_push(&r.quads, q) or_return
	return _append_run(r, {kind = .Quad, first = first, count = 1})
}

// _encode_text puts the line's ascent at the top of its rect, where layout measured it.
@(private = "file")
_encode_text :: proc(r: ^Gui_Renderer, c: ^gui.Cmd, clip: prim.Clip) -> prim.Push_Error {
	if len(c.text) == 0 do return .None
	style := _text_style(r, c.font_size, c.font_weight)
	line, shape_err := sprite.text_shape(&r.shaper, c.text, style)
	if shape_err != .None do return _layout_push_error(shape_err)

	pos := [2]f32{c.rect.x, c.rect.y + line.ascent} * r.density
	glyphs := sprite.sprite_push_text(&r.sprites, c.text, style, pos, _premul(c.color, c.opacity), clip, c.rotation, c.pivot * r.density) or_return
	if glyphs.count == {} do return .None // only blanks
	return _append_run(r, {kind = .Sprite, glyphs = glyphs})
}

// _append_run adds run to the last one when that keeps the paint order, else starts a new one.
@(private = "file")
_append_run :: proc(r: ^Gui_Renderer, run: Gui_Run) -> prim.Push_Error {
	if r.run_count > 0 && _run_merge(&r.runs[r.run_count - 1], run) do return .None
	if r.run_count >= len(r.runs) do return .Full
	r.runs[r.run_count] = run
	r.run_count += 1
	return .None
}

// _run_merge reports whether next became part of last. Instances that got no run leave a gap,
// so ranges must also touch.
@(private)
_run_merge :: proc "contextless" (last: ^Gui_Run, next: Gui_Run) -> bool {
	if last.kind != next.kind do return false
	switch last.kind {
	case .Quad, .Shadow, .Image:
		if last.first + last.count != next.first do return false
		last.count += next.count
		return true
	case .Sprite:
		// A range draws its mono glyphs before its colour ones: mono glyphs that follow
		// colour ones would move below them.
		if last.glyphs.count[.Color] > 0 && next.glyphs.count[.Mono] > 0 do return false
		if last.glyphs.first + last.glyphs.count != next.glyphs.first do return false
		last.glyphs.count += next.glyphs.count
		return true
	case .Custom:
	}
	return false
}

@(private = "file")
_draw_run :: proc(
	r: ^Gui_Renderer,
	pass: contract.Gpu_RenderPassEncoder,
	run: Gui_Run,
	cmds: []gui.Cmd,
	host: Gui_Host,
) -> prim.Push_Error {
	switch run.kind {
	case .Quad:
		if !quad.quad_draw(&r.quads, pass, run.first, run.count) do return .Backend_Unavailable
	case .Shadow:
		shadow.shadow_draw(&r.shadows, pass, run.first, run.count)
	case .Image:
		if !cmd_image.image_draw(&r.images, pass, run.first, run.count) do return .Backend_Unavailable
	case .Sprite:
		sprite.sprite_draw(&r.sprites, pass, run.glyphs)
	case .Custom:
		c := &cmds[run.first]
		return host.draw_custom(host.user, pass, {
			custom      = c.custom,
			rect        = _physical_rect(r, c.rect),
			radius      = c.radius * r.density,
			opacity     = c.opacity,
			clip        = run.clip,
			screen_size = r.screen,
			density     = r.density,
		})
	}
	return .None
}

// _clip_push opens a clip inside the current one. Also on an error it opens a level, so that
// the matching pop stays matched; content of that level is hidden.
@(private)
_clip_push :: proc "contextless" (s: ^Clip_Stack, clip: prim.Clip) -> prim.Push_Error {
	if s.overflowed > 0 || s.depth >= len(s.entries) {
		s.overflowed += 1
		return .Full
	}
	entry: prim.Clip
	err := prim.Push_Error.Invalid_Args
	if _clip_valid(clip) {
		entry, err = clip, .None
		if s.depth > 0 do entry = _clip_intersect(s.entries[s.depth - 1], clip)
	}
	s.entries[s.depth] = entry
	s.depth += 1
	return err
}

@(private)
_clip_pop :: proc "contextless" (s: ^Clip_Stack) -> prim.Push_Error {
	if s.overflowed > 0 {
		s.overflowed -= 1
		return .None
	}
	if s.depth == 0 do return .Invalid_Args
	s.depth -= 1
	return .None
}

// _clip_current returns the clip for a pipeline; visible is false when it hides everything.
@(private)
_clip_current :: proc "contextless" (s: ^Clip_Stack) -> (clip: prim.Clip, visible: bool) {
	if s.overflowed > 0 do return {}, false
	if s.depth == 0 do return prim.CLIP_NONE, true
	clip = s.entries[s.depth - 1]
	return clip, !_clip_empty(clip)
}

// _clip_intersect returns the part of inner inside outer. Two rounded rects seldom meet in
// another one, and a pipeline takes only one. The rect is always exact; the radius is that of
// the clip whose rect it is, the larger when both are the same, and 0 when it is neither's.
// So a corner may show a little too much, but nothing visible is ever cut.
@(private)
_clip_intersect :: proc "contextless" (outer, inner: prim.Clip) -> prim.Clip {
	if _clip_empty(outer) || _clip_empty(inner) do return {}
	in_outer := _rect_contains(outer.rect, inner.rect)
	in_inner := _rect_contains(inner.rect, outer.rect)
	if in_outer && in_inner do return {rect = inner.rect, radius = max(_clip_radius(outer), _clip_radius(inner))}
	if in_outer do return inner
	if in_inner do return outer

	x0, y0 := max(outer.rect.x, inner.rect.x), max(outer.rect.y, inner.rect.y)
	x1 := min(outer.rect.x + outer.rect.z, inner.rect.x + inner.rect.z)
	y1 := min(outer.rect.y + outer.rect.w, inner.rect.y + inner.rect.w)
	if x1 <= x0 || y1 <= y0 do return {}
	return {rect = {x0, y0, x1 - x0, y1 - y0}}
}

// _clip_radius is the radius that can be drawn: at most half the shorter side.
@(private = "file")
_clip_radius :: proc "contextless" (c: prim.Clip) -> f32 {
	return min(c.radius, min(c.rect.z, c.rect.w) * 0.5)
}

@(private = "file")
_clip_empty :: proc "contextless" (c: prim.Clip) -> bool {
	return c.rect.z <= 0 || c.rect.w <= 0
}

// Comparisons with NaN are false, so this also rejects NaN.
@(private = "file")
_clip_valid :: proc "contextless" (c: prim.Clip) -> bool {
	for v in c.rect do if !(abs(v) <= max(f32)) do return false
	return c.rect.z >= 0 && c.rect.w >= 0 && c.radius >= 0 && c.radius <= max(f32)
}

@(private = "file")
_rect_contains :: proc "contextless" (outer, inner: [4]f32) -> bool {
	return inner.x >= outer.x &&
		inner.y >= outer.y &&
		inner.x + inner.z <= outer.x + outer.z &&
		inner.y + inner.w <= outer.y + outer.w
}

@(private = "file")
_physical_rect :: proc "contextless" (r: ^Gui_Renderer, rect: gui.Layout_Rect) -> [4]f32 {
	return [4]f32{rect.x, rect.y, rect.w, rect.h} * r.density
}

@(private = "file")
_premul :: proc "contextless" (color: gui.Color, opacity: f32) -> prim.Color_Premul {
	return prim.color_premul_scale_alpha(prim.color_premul_from_u32(u32(color)), opacity)
}

@(private = "file")
_text_style :: proc "contextless" (r: ^Gui_Renderer, font_size: f32, weight: gui.Font_Weight) -> sprite.Text_Style {
	return {weight = SPRITE_WEIGHT[weight], size_px = font_size, density = r.density}
}

@(private = "file")
_positive :: proc "contextless" (v: f32) -> bool {
	return v > 0 && !math.is_inf(v)
}

@(private = "file")
_layout_push_error :: proc "contextless" (err: tc.Error) -> prim.Push_Error {
	switch err {
	case .None:
		return .None
	case .Capacity:
		return .Full
	case .Invalid_Argument, .Init_Failed, .File_Not_Found, .Invalid_Font, .Unsupported:
	}
	return .Invalid_Args
}

// gui_renderer_measure_proc is a gui.Text_Measure_Proc; user is the ^Gui_Renderer. gui's proc
// types carry no font weight, so text is measured as Regular. A failure gives a zero size and
// the next encode reports it.
gui_renderer_measure_proc :: proc(user: rawptr, text: string, font_size: f32) -> [2]f32 {
	r := (^Gui_Renderer)(user)
	if r == nil do return {}
	size, err := sprite.text_measure(&r.shaper, text, _text_style(r, font_size, .Regular))
	if err != .None {
		if r.layout_error == .None do r.layout_error = err
		return {}
	}
	return size
}

// gui_renderer_carets_proc is a gui.Text_Carets_Proc; user is the ^Gui_Renderer. When out is
// too small it writes nothing and count is the number of boundaries needed, which gui puts in
// its error message.
gui_renderer_carets_proc :: proc(user: rawptr, text: string, font_size: f32, out: []f32) -> (count: int, ok: bool) {
	r := (^Gui_Renderer)(user)
	if r == nil do return 0, false
	err: tc.Error
	count, err = sprite.text_carets(&r.shaper, text, _text_style(r, font_size, .Regular), out)
	// gui itself reports a caret buffer that is too small.
	if err != .None && err != .Capacity && r.layout_error == .None do r.layout_error = err
	return count, err == .None
}
