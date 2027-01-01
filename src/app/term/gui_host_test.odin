package term

import "core:mem"
import "core:testing"
import "core:time"
import "vendor:sdl3"
import contract "../../../packages/composer/backend"
import "../../../packages/composer/cmd/prim"
import "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import keymap "../../../packages/keymap"
import cursor "../../../packages/vt/cursor"

@(private = "file")
DEVICE := contract.Gpu_Device(uintptr(0xD0))
@(private = "file")
QUEUE := contract.Gpu_Queue(uintptr(0xD1))
@(private = "file")
ENCODER := contract.Gpu_CommandEncoder(uintptr(0xD2))
@(private = "file")
VIEW := contract.Gpu_TextureView(uintptr(0xD3))
@(private = "file")
PASS := contract.Gpu_RenderPassEncoder(uintptr(0xD4))

@(private = "file")
WINDOW :: [2]f32{800, 600}
@(private = "file")
DENSITY :: f32(2)

// ----------------------------------------------------------------------------
// A backend that only counts
// ----------------------------------------------------------------------------

@(private = "file")
Fake_Gpu :: struct {
	next:        uintptr,
	creates:     int,
	destroys:    int,
	fail_create: int, // the create call that returns nil, counted from 1; 0 for none
	passes:      int,
	last_load:   contract.Gpu_Load_Op,
	water_draws: int, // only the water pass uses render_draw
	quad_draws:  int,
}
@(private = "file")
gpu: Fake_Gpu

Saved_Backend :: struct {
	create_shader_module:           type_of(contract.create_shader_module),
	destroy_shader_module:          type_of(contract.destroy_shader_module),
	create_render_pipeline:         type_of(contract.create_render_pipeline),
	destroy_render_pipeline:        type_of(contract.destroy_render_pipeline),
	pipeline_get_bind_group_layout: type_of(contract.pipeline_get_bind_group_layout),
	destroy_bind_group_layout:      type_of(contract.destroy_bind_group_layout),
	create_bind_group:              type_of(contract.create_bind_group),
	destroy_bind_group:             type_of(contract.destroy_bind_group),
	create_sampler:                 type_of(contract.create_sampler),
	destroy_sampler:                type_of(contract.destroy_sampler),
	create_buffer:                  type_of(contract.create_buffer),
	destroy_buffer:                 type_of(contract.destroy_buffer),
	write_buffer:                   type_of(contract.write_buffer),
	create_texture:                 type_of(contract.create_texture),
	destroy_texture:                type_of(contract.destroy_texture),
	create_texture_view:            type_of(contract.create_texture_view),
	destroy_texture_view:           type_of(contract.destroy_texture_view),
	write_texture:                  type_of(contract.write_texture),
	write_texture_region:           type_of(contract.write_texture_region),
	begin_render_pass:              type_of(contract.begin_render_pass),
	end_render_pass:                type_of(contract.end_render_pass),
	render_set_pipeline:            type_of(contract.render_set_pipeline),
	render_set_bind_group:          type_of(contract.render_set_bind_group),
	render_draw:                    type_of(contract.render_draw),
	render_draw_range:              type_of(contract.render_draw_range),
}

_save_backend :: proc() -> Saved_Backend {
	return {
		contract.create_shader_module, contract.destroy_shader_module,
		contract.create_render_pipeline, contract.destroy_render_pipeline,
		contract.pipeline_get_bind_group_layout, contract.destroy_bind_group_layout,
		contract.create_bind_group, contract.destroy_bind_group,
		contract.create_sampler, contract.destroy_sampler,
		contract.create_buffer, contract.destroy_buffer, contract.write_buffer,
		contract.create_texture, contract.destroy_texture,
		contract.create_texture_view, contract.destroy_texture_view,
		contract.write_texture,
		contract.write_texture_region,
		contract.begin_render_pass, contract.end_render_pass,
		contract.render_set_pipeline, contract.render_set_bind_group,
		contract.render_draw, contract.render_draw_range,
	}
}

_restore_backend :: proc(s: Saved_Backend) {
	contract.create_shader_module, contract.destroy_shader_module = s.create_shader_module, s.destroy_shader_module
	contract.create_render_pipeline, contract.destroy_render_pipeline = s.create_render_pipeline, s.destroy_render_pipeline
	contract.pipeline_get_bind_group_layout, contract.destroy_bind_group_layout = s.pipeline_get_bind_group_layout, s.destroy_bind_group_layout
	contract.create_bind_group, contract.destroy_bind_group = s.create_bind_group, s.destroy_bind_group
	contract.create_sampler, contract.destroy_sampler = s.create_sampler, s.destroy_sampler
	contract.create_buffer, contract.destroy_buffer, contract.write_buffer = s.create_buffer, s.destroy_buffer, s.write_buffer
	contract.create_texture, contract.destroy_texture = s.create_texture, s.destroy_texture
	contract.create_texture_view, contract.destroy_texture_view = s.create_texture_view, s.destroy_texture_view
	contract.write_texture = s.write_texture
	contract.write_texture_region = s.write_texture_region
	contract.begin_render_pass, contract.end_render_pass = s.begin_render_pass, s.end_render_pass
	contract.render_set_pipeline, contract.render_set_bind_group = s.render_set_pipeline, s.render_set_bind_group
	contract.render_draw, contract.render_draw_range = s.render_draw, s.render_draw_range
}

@(private = "file")
_make :: proc() -> rawptr {
	gpu.creates += 1
	if gpu.creates == gpu.fail_create do return nil
	gpu.next += 1
	return rawptr(gpu.next)
}

_bind_fake :: proc(fail_create := 0) {
	gpu = {fail_create = fail_create}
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
		return contract.Gpu_RenderPipeline(_make())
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
	contract.write_buffer = proc(_: contract.Gpu_Queue, _: contract.Gpu_Buffer, _: u64, _: rawptr, _: u64) {}
	contract.create_texture = proc(_: contract.Gpu_Device, _, _: u32, _: contract.Gpu_Format, _: contract.Gpu_Texture_Usage) -> contract.Gpu_Texture {
		return contract.Gpu_Texture(_make())
	}
	contract.destroy_texture = proc(_: contract.Gpu_Texture) {gpu.destroys += 1}
	contract.create_texture_view = proc(_: contract.Gpu_Texture) -> contract.Gpu_TextureView {
		return contract.Gpu_TextureView(_make())
	}
	contract.destroy_texture_view = proc(_: contract.Gpu_TextureView) {gpu.destroys += 1}
	contract.write_texture = proc(_: contract.Gpu_Queue, _: contract.Gpu_Texture, _: []u8, _, _: u32) {}
	contract.write_texture_region = proc(_: contract.Gpu_Queue, _: contract.Gpu_Texture, _, _, _, _, _: u32, _: []u8) {}
	contract.begin_render_pass = proc(_: contract.Gpu_CommandEncoder, _: contract.Gpu_TextureView, _: [4]f64, load: contract.Gpu_Load_Op) -> contract.Gpu_RenderPassEncoder {
		gpu.passes += 1
		gpu.last_load = load
		return PASS
	}
	contract.end_render_pass = proc(_: contract.Gpu_RenderPassEncoder) {}
	contract.render_set_pipeline = proc(_: contract.Gpu_RenderPassEncoder, _: contract.Gpu_RenderPipeline) {}
	contract.render_set_bind_group = proc(_: contract.Gpu_RenderPassEncoder, _: u32, _: contract.Gpu_BindGroup) {}
	contract.render_draw = proc(_: contract.Gpu_RenderPassEncoder, _, _: u32) {gpu.water_draws += 1}
	contract.render_draw_range = proc(_: contract.Gpu_RenderPassEncoder, _, _, _, _: u32) {gpu.quad_draws += 1}
}

// ----------------------------------------------------------------------------
// Helpers
// ----------------------------------------------------------------------------

// A dialog of the test's own: a button-like box at (100, 100), a text field at (100, 200).
@(private = "file")
Test_Content :: struct {
	field:     [dynamic]u8,
	show:      bool,
	modal:     bool,
	focus:     bool, // give the field focus
	box_flags: gui.Response,
	wheel:     f32,
}

@(private = "file")
_host_new :: proc(t: ^testing.T, allocator := context.allocator) -> ^Gui_Host_State {
	h := new(Gui_Host_State)
	testing.expect(t, gui_host_init(h, DEVICE, QUEUE, .BGRA8_Unorm, WINDOW, DENSITY, allocator), "init on the fake backend")
	return h
}

@(private = "file")
_host_free :: proc(h: ^Gui_Host_State) {
	gui_host_destroy(h)
	free(h)
}

@(private = "file")
_at :: proc(x, y, w, height: f32) -> gui.Style {
	return {
		position = .Absolute,
		inset    = {left = gui.px(x), top = gui.px(y)},
		width    = gui.px(w),
		height   = gui.px(height),
	}
}

@(private = "file")
_frame :: proc(h: ^Gui_Host_State, c: ^Test_Content, now: time.Duration = 0) {
	ui := &h.ui
	gui.frame_begin(ui, WINDOW.x, WINDOW.y, now)
	if c.show {
		window := _at(0, 0, WINDOW.x, WINDOW.y)
		gui.node_open(ui, "window", window, {flags = {.Modal} if c.modal else {}})
		scroller := _at(100, 100, 50, 50)
		scroller.overflow = {.Hidden, .Hidden}
		box := gui.node_open(ui, "box", scroller, {bg = gui.rgba(255, 0, 0), cursor = .Pointer, flags = {.Hit}})
		c.box_flags = gui.response(ui, box)
		c.wheel = gui.scroll_delta(ui, box).y
		gui.node_close(ui)

		gui.node_open(ui, "holder", _at(100, 200, 200, 40), {})
		gui_widgets.text_field(ui, &c.field, {style = {width = gui.px(200)}})
		gui.node_close(ui)
		gui.node_close(ui)
	}
	gui.frame_end(ui)
	gui_host_frame_done(h)
	gui_host_sync_text_input(h, nil)
}

// gui_rests reports whether what app_gui_wait_ms returned is no animation on its way to an end:
// nothing, a caret's blink, or the steps of a spinner on screen, which never ends. Every other
// animation asks for its next frame sooner than a spinner does.
gui_rests :: proc(app: ^Term_App, wait: i32) -> bool {
	if wait < 0 || wait >= 100 do return true
	if time.Duration(wait) * time.Millisecond <= TOAST_ANIM_FRAME do return false
	for c in gui.commands(&app.gui.ui) do if c.kind == .Border && c.border_dash != {} && c.rotation != 0 do return true
	return false
}

// _settle builds frames until the gui rests, as the app does.
@(private = "file")
_settle :: proc(t: ^testing.T, h: ^Gui_Host_State, c: ^Test_Content, now: time.Duration = 0) {
	for _ in 0 ..< 8 {
		if !gui.wants_frame(&h.ui, now) do return
		_frame(h, c, now)
	}
	testing.expect(t, !gui.wants_frame(&h.ui, now), "the gui comes to rest")
}

_motion :: proc(x, y: f32) -> (ev: sdl3.Event) {
	ev.type = .MOUSE_MOTION
	ev.motion.x, ev.motion.y = x, y
	return
}

_button :: proc(down: bool, x, y: f32, button: u8 = sdl3.BUTTON_LEFT) -> (ev: sdl3.Event) {
	ev.type = .MOUSE_BUTTON_DOWN if down else .MOUSE_BUTTON_UP
	ev.button.x, ev.button.y = x, y
	ev.button.button = button
	ev.button.down = down
	ev.button.clicks = 1
	return
}

_key :: proc(down: bool, key: sdl3.Keycode, scancode: sdl3.Scancode, mod: sdl3.Keymod = {}) -> (ev: sdl3.Event) {
	ev.type = .KEY_DOWN if down else .KEY_UP
	ev.key.key = key
	ev.key.scancode = scancode
	ev.key.mod = mod
	ev.key.down = down
	return
}

_text :: proc(s: cstring) -> (ev: sdl3.Event) {
	ev.type = .TEXT_INPUT
	ev.text.text = s
	return
}

_send :: proc(h: ^Gui_Host_State, ev: sdl3.Event, pane_holds_pointer := false) -> bool {
	ev := ev
	return gui_host_event(h, &ev, pane_holds_pointer)
}

@(private = "file")
_focus_field :: proc(t: ^testing.T, h: ^Gui_Host_State, c: ^Test_Content) {
	testing.expect(t, _send(h, _button(true, 110, 205)), "a press on the field")
	_settle(t, h, c)
	testing.expect(t, _send(h, _button(false, 110, 205)), "its release")
	_settle(t, h, c)
	testing.expect(t, gui_host_takes_keys(h), "the field has focus")
}

// ----------------------------------------------------------------------------
// Tests
// ----------------------------------------------------------------------------

@(test)
test_gui_host_lifecycle :: proc(t: ^testing.T) {
	saved := _save_backend()
	defer _restore_backend(saved)
	_bind_fake()

	heap: mem.Tracking_Allocator
	mem.tracking_allocator_init(&heap, context.allocator)
	defer mem.tracking_allocator_destroy(&heap)

	h := new(Gui_Host_State)
	defer free(h)
	gui_host_destroy(nil)
	gui_host_destroy(h) // never made

	testing.expect(t, gui_host_init(h, DEVICE, QUEUE, .BGRA8_Unorm, WINDOW, DENSITY, mem.tracking_allocator(&heap)))
	testing.expect(t, h.ready && h.water.available && h.renderer.available)
	testing.expect_value(t, h.renderer.screen, WINDOW * DENSITY)
	creates := gpu.creates

	// A new size keeps the GPU objects; a new density makes the water pass again.
	gui_host_resize(h, {400, 300}, DENSITY)
	testing.expect_value(t, h.renderer.screen, [2]f32{800, 600})
	testing.expect_value(t, gpu.creates, creates)
	gui_host_resize(h, {400, 300}, 1)
	testing.expect_value(t, h.renderer.density, 1)
	testing.expect(t, gpu.creates > creates && h.water.available)
	gui_host_resize(h, {0, 300}, 1) // refused: the old size stays
	testing.expect_value(t, h.size, [2]f32{400, 300})

	gui_host_destroy(h)
	gui_host_destroy(h)
	testing.expect(t, !h.ready)
	testing.expect_value(t, gpu.destroys, gpu.creates)
	testing.expect_value(t, len(heap.allocation_map), 0)
}

@(test)
test_gui_host_init_failures_leave_nothing :: proc(t: ^testing.T) {
	saved := _save_backend()
	defer _restore_backend(saved)
	heap: mem.Tracking_Allocator
	mem.tracking_allocator_init(&heap, context.allocator)
	defer mem.tracking_allocator_destroy(&heap)
	h := new(Gui_Host_State)
	defer free(h)

	_bind_fake()
	testing.expect(t, gui_host_init(h, DEVICE, QUEUE, .BGRA8_Unorm, WINDOW, DENSITY, mem.tracking_allocator(&heap)))
	gui_host_destroy(h)
	last := gpu.creates // the water pass makes the last GPU objects
	for fail in ([2]int{1, last}) {
		_bind_fake(fail_create = fail)
		testing.expect(t, !gui_host_init(h, DEVICE, QUEUE, .BGRA8_Unorm, WINDOW, DENSITY, mem.tracking_allocator(&heap)))
		testing.expect(t, !h.ready)
		testing.expect_value(t, gpu.destroys, gpu.creates - 1)
		testing.expect_value(t, len(heap.allocation_map), 0)
	}
	_bind_fake()
	testing.expect(t, !gui_host_init(h, DEVICE, QUEUE, .BGRA8_Unorm, WINDOW, 0, mem.tracking_allocator(&heap)), "no density")
	testing.expect_value(t, len(heap.allocation_map), 0)

	// Every call is safe on a host that is not there.
	testing.expect(t, !_send(h, _motion(1, 1)))
	testing.expect(t, !gui_host_takes_keys(h))
	testing.expect(t, !gui_host_frame(h, 0, true))
	testing.expect(t, !gui_host_encode(h, ENCODER, VIEW, WINDOW, nil, .Load))
	testing.expect_value(t, gui_host_wait_ms(h, 0), -1)
}

@(test)
test_gui_host_empty_leaves_input_to_panes :: proc(t: ^testing.T) {
	saved := _save_backend()
	defer _restore_backend(saved)
	_bind_fake()
	h := _host_new(t)
	defer _host_free(h)

	testing.expect_value(t, gui_host_wait_ms(h, 0), 0)
	_ = gui_host_frame(h, 0, false)
	testing.expect_value(t, gui_host_wait_ms(h, 0), -1)

	edit: sdl3.Event
	edit.type = .TEXT_EDITING
	edit.edit.text = "に"
	wheel: sdl3.Event
	wheel.type = .MOUSE_WHEEL
	wheel.wheel.y = 1
	leave: sdl3.Event
	leave.type = .WINDOW_MOUSE_LEAVE
	for ev in ([?]sdl3.Event {
		_motion(100, 100), _button(true, 100, 100), _motion(120, 100), _button(false, 120, 100), wheel, leave,
		_key(true, sdl3.K_TAB, .TAB), _key(false, sdl3.K_TAB, .TAB), _text("a"), edit,
	}) {
		testing.expectf(t, !_send(h, ev), "%v belongs to the pane", ev.type)
	}
	// 0 Hz: none of it asks for a gui frame.
	testing.expect_value(t, gui_host_wait_ms(h, time.Hour), -1)
	testing.expect(t, !gui_host_frame(h, time.Hour, false))
	testing.expect(t, !gui_host_encode(h, ENCODER, VIEW, WINDOW * DENSITY, nil, .Load))
	testing.expect_value(t, gpu.passes, 0)
}

@(test)
test_gui_host_routes_the_pointer :: proc(t: ^testing.T) {
	saved := _save_backend()
	defer _restore_backend(saved)
	_bind_fake()
	h := _host_new(t)
	defer _host_free(h)
	c := Test_Content{show = true}
	defer delete(c.field)
	_settle(t, h, &c)

	testing.expect(t, !_send(h, _motion(10, 10)), "beside the box")
	testing.expect_value(t, gui_host_wait_ms(h, 0), -1)
	testing.expect(t, _send(h, _motion(110, 110)), "over the box")
	_settle(t, h, &c)
	testing.expect_value(t, c.box_flags, gui.Response{.Hovered})
	testing.expect_value(t, gui_host_cursor(h), cursor.Mouse_Cursor.Pointer)

	// Leaving the box is told to the gui once, though the motion is the pane's.
	testing.expect(t, !_send(h, _motion(10, 10)))
	testing.expect(t, gui.wants_frame(&h.ui, 0))
	_settle(t, h, &c)
	testing.expect_value(t, c.box_flags, gui.Response{})

	// A drag that began on the box stays with the gui outside of it, up to the release.
	testing.expect(t, _send(h, _button(true, 110, 110)))
	_settle(t, h, &c)
	testing.expect(t, .Pressed in c.box_flags)
	testing.expect(t, _send(h, _motion(500, 500)))
	testing.expect(t, _send(h, _button(false, 500, 500)))
	testing.expect(t, !h.pointer_inside)
	_settle(t, h, &c)
	testing.expect(t, .Pressed not_in c.box_flags)
	testing.expect(t, !_send(h, _motion(500, 501)))

	// And one that began in a pane stays there.
	testing.expect(t, !_send(h, _motion(110, 110), pane_holds_pointer = true))
	testing.expect(t, !_send(h, _button(false, 110, 110), pane_holds_pointer = true))

	// The other buttons do nothing in the gui, but do not reach what is below it.
	testing.expect(t, _send(h, _button(true, 110, 110, sdl3.BUTTON_RIGHT)))
	testing.expect(t, !gui.mouse_down(&h.ui))
	testing.expect(t, _send(h, _button(false, 110, 110, sdl3.BUTTON_RIGHT)))
	testing.expect(t, !_send(h, _button(false, 110, 110, sdl3.BUTTON_RIGHT)), "a release without its press")

	wheel: sdl3.Event
	wheel.type = .MOUSE_WHEEL
	wheel.wheel.y = -1 // towards the user
	wheel.wheel.mouse_x, wheel.wheel.mouse_y = 110, 110
	testing.expect(t, _send(h, wheel))
	_frame(h, &c)
	testing.expect_value(t, c.wheel, GUI_WHEEL_STEP)

	leave: sdl3.Event
	leave.type = .WINDOW_MOUSE_LEAVE
	testing.expect(t, !_send(h, leave), "legacy chrome hears of it too")
	testing.expect(t, !h.pointer_inside)

	// The box goes away under a resting pointer.
	_ = _send(h, _motion(110, 110))
	c.show = false
	_frame(h, &c)
	testing.expect(t, !h.pointer_inside)
}

@(test)
test_gui_host_routes_keys_text_and_preedit :: proc(t: ^testing.T) {
	saved := _save_backend()
	defer _restore_backend(saved)
	_bind_fake()
	h := _host_new(t)
	defer _host_free(h)
	c := Test_Content{show = true}
	defer delete(c.field)
	_settle(t, h, &c)

	// Pressed in the pane, released after the gui got focus: the pane hears the release.
	testing.expect(t, !_send(h, _key(true, sdl3.K_X, .X)))
	_focus_field(t, h, &c)
	testing.expect(t, h.text_active && h.text_rect.h > 0, "the input method knows the caret")
	testing.expect(t, !_send(h, _key(false, sdl3.K_X, .X)))

	testing.expect(t, _send(h, _key(true, sdl3.K_A, .A)))
	testing.expect(t, _send(h, _text("a")))
	testing.expect(t, _send(h, _key(false, sdl3.K_A, .A)))
	_settle(t, h, &c)
	testing.expect_value(t, string(c.field[:]), "a")

	edit: sdl3.Event
	edit.type = .TEXT_EDITING
	edit.edit.text = "にほ"
	edit.edit.start = 1 // one character is three bytes
	testing.expect(t, _send(h, edit))
	text, caret := gui.preedit(&h.ui)
	testing.expect_value(t, text, "にほ")
	testing.expect_value(t, caret, 3)
	edit.edit.start = -1 // not set
	_ = _send(h, edit)
	_, caret = gui.preedit(&h.ui)
	testing.expect_value(t, caret, 6)
	testing.expect(t, _send(h, _text("日本")))
	text, _ = gui.preedit(&h.ui)
	testing.expect_value(t, text, "")
	_settle(t, h, &c)
	testing.expect_value(t, string(c.field[:]), "a日本")

	// A press on the pane ends the focus. Keys go to the pane at once, not a frame later.
	_ = _send(h, edit)
	testing.expect(t, _send(h, _key(true, sdl3.K_B, .B)))
	testing.expect(t, !_send(h, _button(true, 600, 500)), "the pane gets the press")
	testing.expect(t, !_send(h, _key(true, sdl3.K_C, .C)))
	testing.expect(t, !_send(h, _text("c")))
	testing.expect(t, _send(h, _key(false, sdl3.K_B, .B)), "a key pressed in the gui is released there")
	testing.expect(t, !_send(h, _button(false, 600, 500)))
	_settle(t, h, &c)
	testing.expect_value(t, h.ui.focus, gui.Id(0))
	testing.expect(t, !h.text_active)
	text, _ = gui.preedit(&h.ui)
	testing.expect_value(t, text, "")
	testing.expect_value(t, string(c.field[:]), "a日本")
}

@(test)
test_gui_host_shortcuts_and_modals :: proc(t: ^testing.T) {
	for platform in keymap.Platform {
		km: keymap.Keymap
		problems, ok := term_gui_keymap_init(&km, platform)
		testing.expectf(t, ok, "%v keymap: %v", platform, problems)
		keymap.keymap_destroy(&km)
	}

	saved := _save_backend()
	defer _restore_backend(saved)
	_bind_fake()
	h := _host_new(t)
	defer _host_free(h)
	c := Test_Content{show = true}
	defer delete(c.field)
	_settle(t, h, &c)
	_focus_field(t, h, &c)

	// Tab_New: Cmd+T on macOS, Ctrl+Shift+T elsewhere (keymap.odin).
	mod := sdl3.KMOD_LGUI if ODIN_OS == .Darwin else sdl3.KMOD_LCTRL | sdl3.KMOD_LSHIFT
	testing.expect(t, _send(h, _key(true, sdl3.K_T, .T, mod)))
	_settle(t, h, &c)
	testing.expect_value(t, h.action_count, 1)
	testing.expect_value(t, h.actions[0], Action_Id.Tab_New)
	testing.expect_value(t, gui_host_wait_ms(h, 0), 0)
	h.action_count = 0
	_ = _send(h, _key(false, sdl3.K_T, .T, mod))

	// A modal takes every key, focus or not, and lets no shortcut through.
	c.modal = true
	gui.invalidate(&h.ui)
	_settle(t, h, &c)
	testing.expect(t, _send(h, _button(true, 600, 500)), "beside the widgets, but in the modal")
	_ = _send(h, _button(false, 600, 500))
	_settle(t, h, &c)
	testing.expect_value(t, h.ui.focus, gui.Id(0))
	testing.expect(t, _send(h, _key(true, sdl3.K_T, .T, mod)))
	testing.expect(t, _send(h, _text("t")))
	_settle(t, h, &c)
	testing.expect_value(t, h.action_count, 0)
	testing.expect_value(t, len(c.field), 0)
}

@(test)
test_gui_host_sleeps_until_next_wake :: proc(t: ^testing.T) {
	saved := _save_backend()
	defer _restore_backend(saved)
	_bind_fake()
	h := _host_new(t)
	defer _host_free(h)
	c := Test_Content{show = true}
	defer delete(c.field)
	_settle(t, h, &c)
	testing.expect_value(t, gui_host_wait_ms(h, 0), -1)

	// The caret of a focused field blinks: one wake per half-period, none in between.
	_focus_field(t, h, &c)
	wait := gui_host_wait_ms(h, 0)
	blink := i32(gui.DEFAULT_CARET_BLINK_INTERVAL / time.Millisecond)
	testing.expectf(t, wait > 0 && wait <= blink, "waits %d ms", wait)
	due, _ := gui.next_wake(&h.ui)
	testing.expect_value(t, gui_host_wait_ms(h, due - time.Microsecond), 1) // never 0 too early
	testing.expect_value(t, gui_host_wait_ms(h, due), 0)

	// The app asks nothing of a hidden window's gui.
	app := new(Term_App)
	defer free(app)
	testing.expect_value(t, app_gui_wait_ms(app), -1)
}

@(test)
test_gui_host_draws_the_water :: proc(t: ^testing.T) {
	saved := _save_backend()
	defer _restore_backend(saved)
	_bind_fake()
	h := _host_new(t)
	defer _host_free(h)
	_ = gui_host_frame(h, 0, false)
	testing.expect_value(t, len(gui.commands(&h.ui)), 0)

	drop: Drop_Effect_State
	drop_effect_init(&drop)
	drop_effect_on_drop(&drop, {800, 600}, 1, {0, 0, 1600, 1200})
	drop_effect_update(&drop, 0.04)
	layer := [2]f32{1792, 1280} // larger than the window, as composer layers are

	for frame in 1 ..= 3 {
		testing.expect(t, gui_host_frame(h, 0, drop_effect_has_waves(&drop)), "water moves in every frame")
		testing.expect(t, gui_host_encode(h, ENCODER, VIEW, layer, drop.splashes[:], .Load))
		testing.expect_value(t, gpu.water_draws, frame)
		drop_effect_update(&drop, 0.02)
	}
	testing.expect_value(t, h.draw_error, prim.Push_Error.None)
	testing.expect_value(t, gpu.last_load, contract.Gpu_Load_Op.Load)
	testing.expect_value(t, h.water.frame.screen_size, layer)
	testing.expect_value(t, h.water.frame.waves[0].center, [2]f32{800, 600})
	_ = gui_host_encode(h, ENCODER, VIEW, layer, drop.splashes[:], .Clear)
	testing.expect_value(t, gpu.last_load, contract.Gpu_Load_Op.Clear)

	// The water does not take the mouse.
	testing.expect(t, !_send(h, _motion(400, 300)))

	// Its last frame is wiped once; then the gui rests.
	testing.expect(t, gui_host_frame(h, 0, false))
	testing.expect(t, !gui_host_frame(h, 0, false))
	testing.expect_value(t, gui_host_wait_ms(h, 0), -1)
}

@(test)
test_gui_host_steady_frames_do_not_allocate :: proc(t: ^testing.T) {
	saved := _save_backend()
	defer _restore_backend(saved)
	_bind_fake()
	heap, temp: mem.Tracking_Allocator
	mem.tracking_allocator_init(&heap, context.allocator)
	mem.tracking_allocator_init(&temp, context.temp_allocator)
	defer mem.tracking_allocator_destroy(&heap)
	defer mem.tracking_allocator_destroy(&temp)

	h := _host_new(t, mem.tracking_allocator(&heap))
	defer free(h)
	c := Test_Content{show = true}
	defer delete(c.field)
	reserve(&c.field, 256)
	_settle(t, h, &c)
	_focus_field(t, h, &c)
	drop: Drop_Effect_State
	drop_effect_init(&drop)
	drop_effect_on_drop(&drop, {800, 600}, 1, {0, 0, 1600, 1200})

	run :: proc(h: ^Gui_Host_State, c: ^Test_Content, drop: ^Drop_Effect_State, frame: int) {
		_ = _send(h, _motion(f32(100 + frame % 60), 110))
		_ = _send(h, _key(true, sdl3.K_A, .A))
		_ = _send(h, _text("a"))
		_ = _send(h, _key(false, sdl3.K_A, .A))
		_ = _send(h, _key(true, sdl3.K_BACKSPACE, .BACKSPACE))
		_ = _send(h, _key(false, sdl3.K_BACKSPACE, .BACKSPACE))
		now := time.Duration(frame) * 16 * time.Millisecond
		_ = gui_host_wait_ms(h, now)
		_frame(h, c, now)
		_ = gui_host_encode(h, ENCODER, VIEW, WINDOW * DENSITY, drop.splashes[:], .Load)
		// The app's own frame, with the water.
		gui.invalidate(&h.ui)
		_ = gui_host_frame(h, now, true)
		_ = gui_host_encode(h, ENCODER, VIEW, WINDOW * DENSITY, drop.splashes[:], .Load)
	}
	context.allocator = mem.tracking_allocator(&heap)
	context.temp_allocator = mem.tracking_allocator(&temp)
	for frame in 0 ..< 4 do run(h, &c, &drop, frame) // fills the run and glyph caches
	heap_before, temp_before := heap.total_allocation_count, temp.total_allocation_count
	draws := gpu.quad_draws
	for frame in 4 ..< 64 do run(h, &c, &drop, frame)
	testing.expect_value(t, heap.total_allocation_count, heap_before)
	testing.expect_value(t, temp.total_allocation_count, temp_before)
	testing.expect(t, gpu.quad_draws > draws, "the frames did draw")
	testing.expect_value(t, h.draw_error, prim.Push_Error.None)

	gui_host_destroy(h)
	testing.expect_value(t, len(heap.allocation_map), 0)
}
