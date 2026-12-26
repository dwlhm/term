package cmd

import "core:math"
import "core:mem"
import "core:sync"
import "core:testing"

import contract "../backend"
import "../../gui"
import tc "../../text/core"
import "prim"
import "sprite"

@(private = "file")
FONT_DIR :: #directory + "/../../text/core/tests/fonts"
@(private = "file")
FONT_SANS :: FONT_DIR + "/NotoSans-Regular.ttf"
@(private = "file")
FONT_EMOJI :: FONT_DIR + "/NotoColorEmoji-subset.ttf"

@(private = "file")
DEVICE :: contract.Gpu_Device(uintptr(0xD000))
@(private = "file")
QUEUE :: contract.Gpu_Queue(uintptr(0xE000))
@(private = "file")
ENCODER :: contract.Gpu_CommandEncoder(uintptr(0xC000))
@(private = "file")
TARGET :: contract.Gpu_TextureView(uintptr(0xB000))
@(private = "file")
PASS :: contract.Gpu_RenderPassEncoder(uintptr(0xF000))
@(private = "file")
PICTURE :: contract.Gpu_TextureView(uintptr(0xA000))

@(private = "file")
SCREEN :: [2]f32{800, 600}
@(private = "file")
WHITE :: gui.Color(0xFFFFFFFF)

// Who painted: one entry per draw call or host callback.
@(private = "file")
Painter :: enum {
	Quad,
	Shadow,
	Image,
	Mono,
	Color,
	Custom,
}

@(private = "file")
Paint :: struct {
	by:    Painter,
	first: u32,
	count: u32,
}

// A backend that only records. Every handle is unique.
@(private = "file")
Fake_Gpu :: struct {
	next:            uintptr,
	creates:         int,
	destroys:        int,
	fail_create:     int, // the create call that returns nil, counted from 1; 0 for none
	fail_pass:       bool,
	pipelines:       [5]contract.Gpu_RenderPipeline, // in Painter order: that is the order of creation
	pipeline_count:  int,
	bound:           contract.Gpu_RenderPipeline,
	in_pass:         bool,
	passes_begun:    int,
	passes_ended:    int,
	writes:          int,
	writes_in_pass:  int,
	paints:          [32]Paint,
	paint_count:     int,
	resolves:        int,
	resolve_in_pass: int,
	no_picture:      bool,
	custom_error:    prim.Push_Error,
	last_custom:     Custom_Draw,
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
	return rawptr(gpu.next)
}

@(private = "file")
_paint :: proc(p: Paint) {
	gpu.paints[gpu.paint_count] = p
	gpu.paint_count += 1
}

@(private = "file")
_bind_fake :: proc() {
	gpu = {}
	contract.create_shader_module = proc(_: contract.Gpu_Device, _: string) -> contract.Gpu_ShaderModule {
		return contract.Gpu_ShaderModule(_make())
	}
	contract.destroy_shader_module = proc(_: contract.Gpu_ShaderModule) {gpu.destroys += 1}
	contract.create_render_pipeline = proc(
		_: contract.Gpu_Device,
		_: contract.Gpu_ShaderModule,
		_: string,
		_: contract.Gpu_ShaderModule,
		_: string,
		_: []contract.Gpu_Vertex_Layout,
		_: contract.Gpu_Format,
		_: contract.Gpu_Blend_Mode,
		_: contract.Gpu_Primitive_Topology,
	) -> contract.Gpu_RenderPipeline {
		h := contract.Gpu_RenderPipeline(_make())
		if gpu.pipeline_count < len(gpu.pipelines) {
			gpu.pipelines[gpu.pipeline_count] = h
			gpu.pipeline_count += 1
		}
		return h
	}
	contract.destroy_render_pipeline = proc(_: contract.Gpu_RenderPipeline) {gpu.destroys += 1}
	contract.pipeline_get_bind_group_layout = proc(_: contract.Gpu_RenderPipeline, _: u32) -> contract.Gpu_BindGroupLayout {
		return contract.Gpu_BindGroupLayout(_make())
	}
	contract.destroy_bind_group_layout = proc(_: contract.Gpu_BindGroupLayout) {gpu.destroys += 1}
	contract.create_bind_group = proc(_: contract.Gpu_Device, _: contract.Gpu_BindGroupLayout, _: []contract.Gpu_Bind_Entry) -> contract.Gpu_BindGroup {
		return contract.Gpu_BindGroup(_make())
	}
	contract.destroy_bind_group = proc(_: contract.Gpu_BindGroup) {gpu.destroys += 1}
	contract.create_sampler = proc(_: contract.Gpu_Device) -> contract.Gpu_Sampler {
		return contract.Gpu_Sampler(_make())
	}
	contract.destroy_sampler = proc(_: contract.Gpu_Sampler) {gpu.destroys += 1}
	contract.create_buffer = proc(_: contract.Gpu_Device, _: u64, _: contract.Gpu_Buffer_Usage, _: bool) -> contract.Gpu_Buffer {
		return contract.Gpu_Buffer(_make())
	}
	contract.destroy_buffer = proc(_: contract.Gpu_Buffer) {gpu.destroys += 1}
	contract.write_buffer = proc(_: contract.Gpu_Queue, _: contract.Gpu_Buffer, _: u64, _: rawptr, _: u64) {
		gpu.writes += 1
		if gpu.in_pass do gpu.writes_in_pass += 1
	}
	contract.create_texture = proc(_: contract.Gpu_Device, _, _: u32, _: contract.Gpu_Format, _: contract.Gpu_Texture_Usage) -> contract.Gpu_Texture {
		return contract.Gpu_Texture(_make())
	}
	contract.destroy_texture = proc(_: contract.Gpu_Texture) {gpu.destroys += 1}
	contract.create_texture_view = proc(_: contract.Gpu_Texture) -> contract.Gpu_TextureView {
		return contract.Gpu_TextureView(_make())
	}
	contract.destroy_texture_view = proc(_: contract.Gpu_TextureView) {gpu.destroys += 1}
	contract.write_texture_region = proc(_: contract.Gpu_Queue, _: contract.Gpu_Texture, _, _, _, _, _: u32, _: []u8) {}
	contract.begin_render_pass = proc(_: contract.Gpu_CommandEncoder, _: contract.Gpu_TextureView, _: [4]f64, _: contract.Gpu_Load_Op) -> contract.Gpu_RenderPassEncoder {
		if gpu.fail_pass do return nil
		gpu.passes_begun += 1
		gpu.in_pass = true
		return PASS
	}
	contract.end_render_pass = proc(_: contract.Gpu_RenderPassEncoder) {
		gpu.passes_ended += 1
		gpu.in_pass = false
	}
	contract.render_set_pipeline = proc(_: contract.Gpu_RenderPassEncoder, p: contract.Gpu_RenderPipeline) {gpu.bound = p}
	contract.render_set_bind_group = proc(_: contract.Gpu_RenderPassEncoder, _: u32, _: contract.Gpu_BindGroup) {}
	contract.render_draw_range = proc(_: contract.Gpu_RenderPassEncoder, _, count, _, first: u32) {
		for p, i in gpu.pipelines {
			if p == gpu.bound do _paint({Painter(i), first, count})
		}
	}
}

@(private = "file")
_host :: proc() -> Gui_Host {
	return {
		user = &gpu,
		resolve_image = proc(user: rawptr, image: gui.Image_Ref) -> contract.Gpu_TextureView {
			g := (^Fake_Gpu)(user)
			g.resolves += 1
			if g.in_pass do g.resolve_in_pass += 1
			return nil if g.no_picture else PICTURE
		},
		draw_custom = proc(user: rawptr, pass: contract.Gpu_RenderPassEncoder, draw: Custom_Draw) -> prim.Push_Error {
			g := (^Fake_Gpu)(user)
			g.last_custom = draw
			if g.in_pass && pass == PASS do _paint({.Custom, u32(draw.custom), 1})
			return g.custom_error
		},
	}
}

@(private = "file")
_config :: proc() -> Gui_Renderer_Config {
	return {fonts = {weights = #partial {.Regular = {path = FONT_SANS}}}}
}

// _setup returns a renderer with density 2; end the test with _teardown.
@(private = "file")
_setup :: proc(t: ^testing.T, cfg: Gui_Renderer_Config, allocator := context.allocator) -> ^Gui_Renderer {
	sync.mutex_lock(&gpu_lock)
	_bind_fake()
	r := new(Gui_Renderer)
	err := gui_renderer_init(r, DEVICE, QUEUE, .BGRA8_Unorm, cfg, allocator)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, gui_renderer_set_target(r, SCREEN, 2), prim.Push_Error.None)
	return r
}

@(private = "file")
_teardown :: proc(t: ^testing.T, r: ^Gui_Renderer) {
	gui_renderer_destroy(r)
	testing.expect_value(t, gpu.destroys, gpu.creates)
	free(r)
	sync.mutex_unlock(&gpu_lock)
}

@(private = "file")
_encode :: proc(r: ^Gui_Renderer, cmds: []gui.Cmd) -> prim.Push_Error {
	gpu.paint_count = 0
	return gui_renderer_encode(r, ENCODER, cmds, TARGET, _host())
}

@(private = "file")
_expect_paints :: proc(t: ^testing.T, want: []Paint, loc := #caller_location) {
	testing.expect_value(t, gpu.paint_count, len(want), loc)
	for w, i in want do testing.expect_value(t, gpu.paints[i], w, loc)
}

@(private = "file")
_rect :: proc(rect: gui.Layout_Rect) -> gui.Cmd {
	return {kind = .Rect, color = WHITE, rect = rect, opacity = 1}
}

@(private = "file")
_text :: proc(text: string) -> gui.Cmd {
	return {kind = .Text, color = WHITE, rect = {10, 20, 100, 20}, font_size = 16, opacity = 1, text = text}
}

@(private = "file")
_image :: proc() -> gui.Cmd {
	return {kind = .Image, rect = {0, 0, 10, 10}, opacity = 1, image = {key = 7, version = 1, uv = {0, 0, 1, 1}}}
}

@(private = "file")
_shadow :: proc() -> gui.Cmd {
	return {kind = .Shadow, color = WHITE, rect = {0, 0, 10, 10}, opacity = 1, shadow = {blur = 4, color = WHITE}}
}

@(private = "file")
_custom :: proc(id: u64) -> gui.Cmd {
	return {kind = .Custom, rect = {1, 2, 3, 4}, radius = 5, opacity = 0.5, custom = id}
}

@(private = "file")
_clip :: proc(rect: gui.Layout_Rect, radius: f32 = 0) -> gui.Cmd {
	return {kind = .Clip_Push, rect = rect, radius = radius, opacity = 1}
}

@(private = "file")
POP :: gui.Cmd{kind = .Clip_Pop, opacity = 1}

@(test)
test_gui_renderer_init_rejects_bad_input_and_leaks_nothing :: proc(t: ^testing.T) {
	sync.mutex_lock(&gpu_lock)
	defer sync.mutex_unlock(&gpu_lock)
	_bind_fake()

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)

	r := new(Gui_Renderer)
	defer free(r)
	cfg := _config()
	invalid := Gui_Init_Error(Gui_Renderer_Error.Invalid_Args)
	testing.expect_value(t, gui_renderer_init(nil, DEVICE, QUEUE, .BGRA8_Unorm, cfg, tracked), invalid)
	testing.expect_value(t, gui_renderer_init(r, nil, QUEUE, .BGRA8_Unorm, cfg, tracked), invalid)
	testing.expect_value(t, gui_renderer_init(r, DEVICE, nil, .BGRA8_Unorm, cfg, tracked), invalid)
	testing.expect_value(t, gui_renderer_init(r, DEVICE, QUEUE, .Undefined, cfg, tracked), invalid)
	cfg.max_runs = -1
	testing.expect_value(t, gui_renderer_init(r, DEVICE, QUEUE, .BGRA8_Unorm, cfg, tracked), invalid)

	no_font := gui_renderer_init(r, DEVICE, QUEUE, .BGRA8_Unorm, {}, tracked)
	testing.expect_value(t, no_font, Gui_Init_Error(tc.Error.Invalid_Argument))
	testing.expect_value(t, gui_renderer_set_target(r, SCREEN, 1), prim.Push_Error.Backend_Unavailable)

	// Fail each GPU object once: whatever was made before it must be freed.
	cfg = _config()
	testing.expect_value(t, gui_renderer_init(r, DEVICE, QUEUE, .BGRA8_Unorm, cfg, tracked), nil)
	gui_renderer_destroy(r)
	total := gpu.creates
	testing.expect(t, total > 0)
	for i in 1 ..= total {
		gpu = {fail_create = i}
		err := gui_renderer_init(r, DEVICE, QUEUE, .BGRA8_Unorm, cfg, tracked)
		testing.expectf(t, err != nil, "create call %d failed, init did not", i)
		testing.expectf(t, gpu.destroys == gpu.creates - 1, "create call %d: %d made, %d freed", i, gpu.creates - 1, gpu.destroys)
	}
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_gui_renderer_paints_in_order_and_batches :: proc(t: ^testing.T) {
	r := _setup(t, _config())
	defer _teardown(t, r)

	border := gui.Cmd{kind = .Border, color = WHITE, rect = {0, 0, 10, 10}, border_width = 1, opacity = 1}
	cmds := [?]gui.Cmd{
		_shadow(), _shadow(),
		_rect({0, 0, 10, 10}), border,
		_image(), _image(),
		_custom(41), _custom(42),
		_text("AB"), _text("C"),
		_rect({5, 5, 10, 10}),
	}
	testing.expect_value(t, _encode(r, cmds[:]), prim.Push_Error.None)
	_expect_paints(t, {
		{.Shadow, 0, 2},
		{.Quad, 0, 2},
		{.Image, 0, 2},
		{.Custom, 41, 1},
		{.Custom, 42, 1},
		{.Mono, 0, 3},
		{.Quad, 2, 1},
	})
	testing.expect_value(t, r.run_count, 7)

	// One upload per pipeline plus the sprite globals, all before the pass.
	testing.expect_value(t, gpu.writes, 5)
	testing.expect_value(t, gpu.writes_in_pass, 0)
	testing.expect_value(t, gpu.resolves, 2)
	testing.expect_value(t, gpu.resolve_in_pass, 0)
	testing.expect_value(t, gpu.passes_begun, 1)
	testing.expect_value(t, gpu.passes_ended, 1)
}

@(test)
test_gui_renderer_keeps_mono_text_above_earlier_emoji :: proc(t: ^testing.T) {
	cfg := _config()
	fallbacks := [?]sprite.Font_Source{{path = FONT_EMOJI}}
	cfg.fonts.fallbacks = fallbacks[:]
	r := _setup(t, cfg)
	defer _teardown(t, r)

	cmds := [?]gui.Cmd{_text("A"), _text("😀"), _text("B")}
	testing.expect_value(t, _encode(r, cmds[:]), prim.Push_Error.None)
	_expect_paints(t, {{.Mono, 0, 1}, {.Color, 0, 1}, {.Mono, 1, 1}})
}

@(test)
test_gui_renderer_scales_to_physical_pixels :: proc(t: ^testing.T) {
	r := _setup(t, _config())
	defer _teardown(t, r)

	box := gui.Cmd{kind = .Rect, color = 0xFF000080, rect = {1, 2, 30, 40}, radius = 3, opacity = 0.5}
	border := box
	border.kind = .Border
	border.border_width = 1.5
	box.top_highlight, box.bottom_shade = 0xFFFFFF80, 0x0000FF80
	drop := box
	drop.kind = .Shadow
	drop.shadow = {offset = {1, -2}, blur = 4, spread = 3}
	cmds := [?]gui.Cmd{_clip({0, 0, 100, 100}, 6), box, border, drop, _custom(9), _text("H"), POP}
	testing.expect_value(t, _encode(r, cmds[:]), prim.Push_Error.None)

	alpha := f32(128) / 255 * 0.5
	clip := prim.Clip{rect = {0, 0, 200, 200}, radius = 12}
	q := r.quads.instances[0]
	testing.expect_value(t, q.rect, [4]f32{2, 4, 60, 80})
	testing.expect_value(t, q.radii, [4]f32{6, 6, 6, 6})
	testing.expect(t, abs(q.fill.r - alpha) < 1e-6 && abs(q.fill.a - alpha) < 1e-6 && q.fill.g == 0)
	testing.expect_value(t, q.clip, clip)
	testing.expect_value(t, q.screen_size, SCREEN)
	testing.expect_value(t, q.top_highlight, prim.Color_Premul(q.fill.a)) // white: every channel is the alpha
	testing.expect_value(t, q.bottom_shade, prim.Color_Premul{0, 0, q.fill.a, q.fill.a})

	b := r.quads.instances[1]
	testing.expect_value(t, b.top_highlight, prim.Color_Premul{})
	testing.expect_value(t, b.bottom_shade, prim.Color_Premul{})
	testing.expect_value(t, b.border_width, f32(3))
	testing.expect_value(t, b.fill, prim.Color_Premul{})
	testing.expect_value(t, b.border_color, q.fill)

	s := r.shadows.instances[0]
	testing.expect_value(t, s.box, q.rect)
	testing.expect_value(t, s.offset, [2]f32{2, -4})
	testing.expect_value(t, s.sigma, f32(4)) // half of the physical blur
	testing.expect_value(t, s.spread, f32(6))
	testing.expect_value(t, s.clip_rect, clip.rect)

	testing.expect_value(t, gpu.last_custom, Custom_Draw{
		custom = 9, rect = {2, 4, 6, 8}, radius = 10, opacity = 0.5, clip = clip, screen_size = SCREEN, density = 2,
	})

	// "H" stands on the baseline: its bottom edge is there, one ascent below the rect's top.
	line, err := sprite.text_shape(&r.shaper, "H", {size_px = 16, density = 2})
	testing.expect_value(t, err, tc.Error.None)
	testing.expect(t, line.ascent > 0)
	glyph := r.sprites.batches[.Mono].instances[0]
	testing.expect_value(t, glyph.rect.y + glyph.rect.w, math.round((20 + line.ascent) * 2))
	testing.expect_value(t, glyph.clip_rect, clip.rect)
}

@(test)
test_gui_renderer_clip_stack :: proc(t: ^testing.T) {
	s: Clip_Stack
	none, visible := _clip_current(&s)
	testing.expect(t, visible)
	testing.expect_value(t, none, prim.CLIP_NONE)
	testing.expect_value(t, _clip_pop(&s), prim.Push_Error.Invalid_Args)

	outer := prim.Clip{rect = {0, 0, 100, 100}, radius = 10}
	testing.expect_value(t, _clip_push(&s, outer), prim.Push_Error.None)

	Case :: struct {
		inner, want: prim.Clip,
		visible:     bool,
	}
	cases := [?]Case{
		{{{20, 20, 40, 40}, 4}, {{20, 20, 40, 40}, 4}, true}, // inside: itself
		{{{-5, -5, 200, 200}, 4}, outer, true}, // around: the outer one
		{{{0, 0, 100, 100}, 0}, outer, true}, // same rect: the larger radius
		{{{50, 60, 100, 100}, 8}, {{50, 60, 50, 40}, 0}, true}, // overlap: square corners
		{{{100, 0, 50, 50}, 0}, {}, false}, // touching
		{{{10, 10, 0, 50}, 0}, {}, false}, // no size
	}
	for c, i in cases {
		testing.expect_value(t, _clip_push(&s, c.inner), prim.Push_Error.None)
		got, vis := _clip_current(&s)
		testing.expectf(t, vis == c.visible && got == c.want, "case %d: got %v %v, want %v %v", i, got, vis, c.want, c.visible)
		testing.expect_value(t, _clip_pop(&s), prim.Push_Error.None)
		back, _ := _clip_current(&s)
		testing.expect_value(t, back, outer)
	}

	// An empty clip stays empty for the clips inside it.
	testing.expect_value(t, _clip_push(&s, {}), prim.Push_Error.None)
	testing.expect_value(t, _clip_push(&s, outer), prim.Push_Error.None)
	_, visible = _clip_current(&s)
	testing.expect(t, !visible)
	testing.expect_value(t, _clip_pop(&s), prim.Push_Error.None)
	testing.expect_value(t, _clip_pop(&s), prim.Push_Error.None)

	// An invalid clip hides its content and still takes its pop.
	bad := [?]prim.Clip{{rect = {math.nan_f32(), 0, 1, 1}}, {rect = {0, 0, -1, 1}}, {rect = {0, 0, 1, 1}, radius = -1}}
	for b in bad {
		testing.expect_value(t, _clip_push(&s, b), prim.Push_Error.Invalid_Args)
		_, visible = _clip_current(&s)
		testing.expect(t, !visible)
		testing.expect_value(t, _clip_pop(&s), prim.Push_Error.None)
	}

	for s.depth < GUI_CLIP_DEPTH do testing.expect_value(t, _clip_push(&s, outer), prim.Push_Error.None)
	for _ in 0 ..< 2 do testing.expect_value(t, _clip_push(&s, outer), prim.Push_Error.Full)
	_, visible = _clip_current(&s)
	testing.expect(t, !visible)
	for _ in 0 ..< 2 do testing.expect_value(t, _clip_pop(&s), prim.Push_Error.None)
	_, visible = _clip_current(&s)
	testing.expect(t, visible)
	for _ in 0 ..< GUI_CLIP_DEPTH do testing.expect_value(t, _clip_pop(&s), prim.Push_Error.None)
	testing.expect_value(t, _clip_pop(&s), prim.Push_Error.Invalid_Args)
}

@(test)
test_gui_renderer_hidden_and_sizeless_commands_paint_nothing :: proc(t: ^testing.T) {
	r := _setup(t, _config())
	defer _teardown(t, r)

	// The clips do not meet: an empty clip must not reach a pipeline as "no clip".
	cmds := [?]gui.Cmd{
		_clip({0, 0, 10, 10}), _clip({50, 50, 10, 10}),
		_rect({50, 50, 5, 5}), _shadow(), _image(), _custom(1), _text("A"),
		POP, POP,
		_rect({0, 0, 0, 10}), _text(""), _text("  "),
	}
	testing.expect_value(t, _encode(r, cmds[:]), prim.Push_Error.None)
	_expect_paints(t, {})

	testing.expect_value(t, _encode(r, nil), prim.Push_Error.None)
	testing.expect_value(t, gpu.passes_ended, 2) // an empty frame still clears its target
}

@(test)
test_gui_renderer_measure_and_carets_match_drawn_text :: proc(t: ^testing.T) {
	r := _setup(t, _config())
	defer _teardown(t, r)
	measure: gui.Text_Measure_Proc = gui_renderer_measure_proc
	carets: gui.Text_Carets_Proc = gui_renderer_carets_proc

	TEXT :: "AVATAR office"
	size := measure(r, TEXT, 16)
	testing.expect(t, size.x > 0 && size.y > 0)
	xs: [32]f32
	n, ok := carets(r, TEXT, 16, xs[:])
	testing.expect(t, ok)
	testing.expect_value(t, n, len(TEXT) + 1)
	testing.expect_value(t, xs[0], f32(0))
	testing.expect(t, abs(xs[n - 1] - size.x) < 0.01)
	for i in 1 ..< n do testing.expect(t, xs[i] > xs[i - 1])

	// Drawing the text reuses the measured run.
	misses := r.shaper.stats.misses
	cmds := [?]gui.Cmd{_text(TEXT)}
	testing.expect_value(t, _encode(r, cmds[:]), prim.Push_Error.None)
	testing.expect_value(t, r.shaper.stats.misses, misses)
	testing.expect_value(t, misses, u64(1))

	// Too small: nothing written, and the count that is needed.
	short := [2]f32{-1, -1}
	n, ok = carets(r, TEXT, 16, short[:])
	testing.expect(t, !ok)
	testing.expect_value(t, n, len(TEXT) + 1)
	testing.expect_value(t, short, [2]f32{-1, -1})
	testing.expect_value(t, r.layout_error, tc.Error.None)

	// A failed measure cannot return an error to gui; the next encode does, once.
	testing.expect_value(t, measure(r, "x", -1), [2]f32{})
	testing.expect_value(t, _encode(r, cmds[:]), prim.Push_Error.Invalid_Args)
	testing.expect_value(t, r.stats.first_failed, NO_COMMAND)
	testing.expect_value(t, _encode(r, cmds[:]), prim.Push_Error.None)

	testing.expect_value(t, measure(nil, "x", 16), [2]f32{})
	_, ok = carets(nil, "x", 16, xs[:])
	testing.expect(t, !ok)
}

@(test)
test_gui_renderer_reports_overflow_and_draws_the_rest :: proc(t: ^testing.T) {
	cfg := _config()
	cfg.quads.max_instances = 2
	cfg.shadows.max_instances = 1
	cfg.images.max_instances = 1
	cfg.sprites.max_mono = 2
	r := _setup(t, cfg)
	defer _teardown(t, r)

	box := _rect({0, 0, 10, 10})
	cmds := [?]gui.Cmd{
		box, box, box,
		_shadow(), _shadow(),
		_image(), _image(),
		_text("AB"), _text("C"),
		_custom(1),
	}
	testing.expect_value(t, _encode(r, cmds[:]), prim.Push_Error.Full)
	testing.expect_value(t, r.stats, Gui_Encode_Stats{errors = 4, first_error = .Full, first_failed = 2})
	_expect_paints(t, {{.Quad, 0, 2}, {.Shadow, 0, 1}, {.Image, 0, 1}, {.Mono, 0, 2}, {.Custom, 1, 1}})

	// The next frame starts clean.
	testing.expect_value(t, _encode(r, cmds[:2]), prim.Push_Error.None)
	testing.expect_value(t, r.stats.errors, 0)
}

@(test)
test_gui_renderer_reports_full_run_list :: proc(t: ^testing.T) {
	cfg := _config()
	cfg.max_runs = 2
	r := _setup(t, cfg)
	defer _teardown(t, r)

	box := _rect({0, 0, 10, 10})
	cmds := [?]gui.Cmd{_shadow(), box, _shadow(), box, _custom(1)}
	testing.expect_value(t, _encode(r, cmds[:]), prim.Push_Error.Full)
	testing.expect_value(t, r.stats, Gui_Encode_Stats{errors = 2, first_error = .Full, first_failed = 2})
	_expect_paints(t, {{.Shadow, 0, 1}, {.Quad, 0, 2}})

	// Instances that got no run leave a gap, and ranges across it must not merge.
	last := Gui_Run{kind = .Quad, first = 0, count = 1}
	testing.expect(t, !_run_merge(&last, {kind = .Quad, first = 2, count = 1}))
	testing.expect(t, _run_merge(&last, {kind = .Quad, first = 1, count = 1}))
	testing.expect_value(t, last.count, u32(2))
}

@(test)
test_gui_renderer_reports_invalid_state :: proc(t: ^testing.T) {
	r := _setup(t, _config())
	defer _teardown(t, r)
	Err :: prim.Push_Error

	nan_box := _rect({math.nan_f32(), 0, 1, 1})
	bad_text := _text("A")
	bad_text.font_size = 0
	bad := [?][]gui.Cmd{
		{nan_box},
		{_rect({0, 0, -1, 1})},
		{bad_text},
		{POP},
		{_clip({0, 0, 1, 1})},
	}
	for cmds, i in bad {
		err := _encode(r, cmds)
		testing.expectf(t, err == .Invalid_Args, "list %d: %v", i, err)
		testing.expect_value(t, gpu.paint_count, 0)
	}

	// Image and Custom without a host, a picture the host lacks, and a host that fails.
	picture := [?]gui.Cmd{_image()}
	custom := [?]gui.Cmd{_rect({0, 0, 1, 1}), _custom(1)}
	testing.expect_value(t, gui_renderer_encode(r, ENCODER, picture[:], TARGET), Err.Invalid_Args)
	testing.expect_value(t, gui_renderer_encode(r, ENCODER, custom[:], TARGET), Err.Invalid_Args)
	gpu.no_picture = true
	testing.expect_value(t, _encode(r, picture[:]), Err.Invalid_Args)
	gpu.custom_error = .Full
	testing.expect_value(t, _encode(r, custom[:]), Err.Full)
	testing.expect_value(t, r.stats.first_failed, 1)
	gpu.custom_error = .None

	// Frame-level failures.
	testing.expect_value(t, gui_renderer_encode(nil, ENCODER, nil, TARGET), Err.Invalid_Args)
	testing.expect_value(t, gui_renderer_encode(r, nil, nil, TARGET), Err.Invalid_Args)
	testing.expect_value(t, gui_renderer_encode(r, ENCODER, nil, nil), Err.Invalid_Args)
	gpu.fail_pass = true
	testing.expect_value(t, _encode(r, nil), Err.Backend_Unavailable)
	testing.expect_value(t, gpu.passes_begun, gpu.passes_ended)

	testing.expect_value(t, gui_renderer_set_target(r, {0, 600}, 1), Err.Invalid_Args)
	testing.expect_value(t, gui_renderer_set_target(r, SCREEN, math.nan_f32()), Err.Invalid_Args)
	testing.expect_value(t, gui_renderer_set_target(r, SCREEN, 0), Err.Invalid_Args)
	testing.expect_value(t, r.density, f32(2))
}

@(test)
test_gui_renderer_steady_frame_allocates_nothing :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)

	r := _setup(t, _config(), tracked)
	cmds := [?]gui.Cmd{
		_shadow(), _clip({0, 0, 200, 200}, 8), _rect({0, 0, 50, 50}), _image(), _custom(1), _text("Hello Term"), POP,
	}
	testing.expect_value(t, _encode(r, cmds[:]), prim.Push_Error.None) // fills the caches

	before, creates := track.total_allocation_count, gpu.creates
	testing.expect(t, before > 0)
	{
		context.allocator = tracked
		context.temp_allocator = tracked
		for _ in 0 ..< 3 {
			size := gui_renderer_measure_proc(r, "Hello Term", 16)
			xs: [16]f32
			_, ok := gui_renderer_carets_proc(r, "Hello Term", 16, xs[:])
			err := _encode(r, cmds[:])
			testing.expect(t, size.x > 0 && ok && err == .None)
		}
	}
	testing.expect_value(t, track.total_allocation_count, before)
	testing.expect_value(t, gpu.creates, creates)

	_teardown(t, r)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
