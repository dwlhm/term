package term

import "core:testing"

import contract "../../../packages/composer/backend"
import terminal_instance "../../core/render/terminal/instance"
import kitty "../../core/render/terminal/kitty"
import core_terminal "../../../packages/vt"
import extension "../../../packages/vt/extension"
import layer "../../../packages/composer/layer"
import sess_feat "../../features/session"

Create_Bind_Group_Proc :: proc(device: contract.Gpu_Device, layout: contract.Gpu_BindGroupLayout, entries: []contract.Gpu_Bind_Entry) -> contract.Gpu_BindGroup
Write_Buffer_Proc      :: proc(queue: contract.Gpu_Queue, buffer: contract.Gpu_Buffer, offset: u64, data: rawptr, size: u64)

_Fallback_Hooks :: struct {
	create:       Create_Texture_Proc,
	view:         Create_View_Proc,
	destroy:      Destroy_Texture_Proc,
	destroy_view: Destroy_View_Proc,
	write:        Write_Texture_Proc,
	bind:         Create_Bind_Group_Proc,
	buf:          Write_Buffer_Proc,
}

_fb_group_id: uintptr = 0x9000

_mock_bind_group :: proc(device: contract.Gpu_Device, layout: contract.Gpu_BindGroupLayout, entries: []contract.Gpu_Bind_Entry) -> contract.Gpu_BindGroup {
	_fb_group_id += 1
	return contract.Gpu_BindGroup(rawptr(_fb_group_id))
}

_mock_write_buffer :: proc(queue: contract.Gpu_Queue, buffer: contract.Gpu_Buffer, offset: u64, data: rawptr, size: u64) {}

_fallback_hooks_install :: proc() -> _Fallback_Hooks {
	h := _Fallback_Hooks{
		create       = contract.create_texture,
		view         = contract.create_texture_view,
		destroy      = contract.destroy_texture,
		destroy_view = contract.destroy_texture_view,
		write        = contract.write_texture,
		bind         = contract.create_bind_group,
		buf          = contract.write_buffer,
	}
	_install_hooks()
	contract.write_texture = _mock_write_texture
	contract.create_bind_group = _mock_bind_group
	contract.write_buffer = _mock_write_buffer
	return h
}

_fallback_hooks_restore :: proc(h: _Fallback_Hooks) {
	_restore_hooks(h.create, h.view, h.destroy, h.destroy_view)
	contract.write_texture = h.write
	contract.create_bind_group = h.bind
	contract.write_buffer = h.buf
}

_fallback_session :: proc() -> ^sess_feat.Terminal_Session {
	s := sess_feat.session_create({cols = 80, rows = 24}, 1, {})
	for i in 0 ..< 10 {
		append(&s.term.surfaces, core_terminal.Terminal_Surface{
			id = u16(i + 1), visible = true, image_id = u32(100 + i), fit = .Contain,
		})
	}
	return s
}

_fallback_wants :: proc(s: ^sess_feat.Terminal_Session) -> [10]App_Layer_Want {
	out: [10]App_Layer_Want
	for i in 0 ..< 10 do out[i] = App_Layer_Want{
		key = {rawptr(s), u16(i + 1)}, rect = {f32(i * 10), 0, 100, 100},
	}
	return out
}

_fallback_renderer :: proc() -> kitty.Kitty_Renderer {
	r: kitty.Kitty_Renderer
	r.available = true
	r.buffer_capacity = 16
	r.instance_data = make([dynamic]terminal_instance.Instance_Record, 0, 16)
	r.draw_batches = make([dynamic]kitty.Kitty_Draw_Batch, 0, 16)
	return r
}

_fallback_pixels :: proc(s: ^sess_feat.Terminal_Session, px: [10][]u8) {
	for i in 0 ..< 10 {
		frames := [1]extension.Kitty_Frame{{width = 2, height = 2, pixels = px[i]}}
		ok := extension.kitty_image_mirror(core_terminal.terminal_kitty_state(&s.term), extension.Kitty_Mirror_Image{
			id = u32(100 + i), width = 2, height = 2, frames = frames[:],
		})
		if !ok do panic("mirror failed")
	}
}

_fallback_fixture :: proc() -> (^sess_feat.Terminal_Session, [10][]u8) {
	s := _fallback_session()
	px: [10][]u8
	for i in 0 ..< 10 {
		px[i] = make([]u8, 16)
	}
	_fallback_pixels(s, px)
	return s, px
}

@test
test_fallback_surfaces_draw_quads_without_layers :: proc(t: ^testing.T) {
	h := _fallback_hooks_install()
	defer _fallback_hooks_restore(h)
	cv := new(Composer_View)
	defer layer.layer_pool_destroy(&cv.pipe.layer_pool)
	defer free(cv)
	_test_view(cv)
	s, px := _fallback_fixture()
	defer {
		for p in px do delete(p)
		sess_feat.session_destroy(s)
	}
	wants := _fallback_wants(s)

	composer_view_sync_app_layers(cv, wants[:])
	testing.expect(t, wants[8].fallback && wants[9].fallback, "two wants miss the layer quota")
	testing.expect(t, s.term.fallback_surface_ids[9] && s.term.fallback_surface_ids[10], "only starved surfaces are marked")

	r := _fallback_renderer()
	defer delete(r.instance_data)
	defer delete(r.draw_batches)
	kitty.kitty_renderer_prepare(&r, &s.term, {0, 0, 800, 600}, 10, 20, 0, 0)
	testing.expect_value(t, len(r.instance_data), 2)
	testing.expect_value(t, len(r.draw_batches), 2)
	testing.expect(t, r.instance_data[0].pos_size == [4]f32{80, 0, 100, 100}, "fallback uses the app fit rect")
	testing.expect(t, r.instance_data[0].uv_rect == [4]f32{0, 0, 1, 1}, "fallback uses the full image crop")
}

@test
test_promoted_fallback_has_no_quad :: proc(t: ^testing.T) {
	h := _fallback_hooks_install()
	defer _fallback_hooks_restore(h)
	cv := new(Composer_View)
	defer layer.layer_pool_destroy(&cv.pipe.layer_pool)
	defer free(cv)
	_test_view(cv)
	s, px := _fallback_fixture()
	defer {
		for p in px do delete(p)
		sess_feat.session_destroy(s)
	}
	wants := _fallback_wants(s)

	composer_view_sync_app_layers(cv, wants[:])
	composer_view_sync_app_layers(cv, wants[1:])
	testing.expect(t, s.term.fallback_surface_ids[10], "the last want still misses a layer")
	testing.expect(t, !s.term.fallback_surface_ids[9], "promoted surface no longer falls back")
	testing.expect(t, wants[8].layer_id != 0 && wants[9].layer_id == 0, "a freed slot promotes the fallback")
}
