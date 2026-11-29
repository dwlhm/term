package term

import "core:testing"

import contract "../../core/render/contract"
import composer "../../../packages/composer"
import layer "../../../packages/composer/layer"
import scheduler "../../../packages/composer/scheduler"
import core_terminal "../../core/terminal"
import extension "../../core/terminal/extension"
import sess_feat "../../features/session"

_pixel_writes, _pixel_write_w, _pixel_write_h: int
_pixel_write_tex: contract.Gpu_Texture

_mock_write_texture :: proc(queue: contract.Gpu_Queue, texture: contract.Gpu_Texture, data: []u8, width, height: u32) {
	_pixel_writes += 1
	_pixel_write_w, _pixel_write_h = int(width), int(height)
	_pixel_write_tex = texture
}

Write_Texture_Proc :: proc(queue: contract.Gpu_Queue, texture: contract.Gpu_Texture, data: []u8, width, height: u32)

Pixel_Hooks :: struct {
	write:       Write_Texture_Proc,
	create:      Create_Texture_Proc,
	view:        Create_View_Proc,
	destroy:     Destroy_Texture_Proc,
	destroy_view: Destroy_View_Proc,
}

_pixel_hooks_install :: proc() -> Pixel_Hooks {
	h := Pixel_Hooks{
		write        = contract.write_texture,
		create       = contract.create_texture,
		view         = contract.create_texture_view,
		destroy      = contract.destroy_texture,
		destroy_view = contract.destroy_texture_view,
	}
	contract.write_texture = _mock_write_texture
	_install_hooks()
	_pixel_writes, _pixel_write_w, _pixel_write_h = 0, 0, 0
	_pixel_write_tex = {}
	_creates, _destroys = 0, 0
	return h
}

_pixel_hooks_restore :: proc(h: Pixel_Hooks) {
	contract.write_texture = h.write
	_restore_hooks(h.create, h.view, h.destroy, h.destroy_view)
}

_pixel_session :: proc(sid: u16, iid: u32, fit: extension.Surface_Fit) -> ^sess_feat.Terminal_Session {
	s := sess_feat.session_create({cols = 80, rows = 24}, 1, {})
	append(&s.term.surfaces, core_terminal.Terminal_Surface{id = sid, visible = true, image_id = iid, fit = fit})
	return s
}

_pixel_mirror :: proc(s: ^sess_feat.Terminal_Session, iid: u32, w, h: int) -> []u8 {
	px := make([]u8, w * h * 4)
	for i in 0 ..< len(px) do px[i] = u8(i)
	frames := [1]extension.Kitty_Frame{{width = w, height = h, pixels = px}}
	ok := extension.kitty_image_mirror(core_terminal.terminal_kitty_state(&s.term), extension.Kitty_Mirror_Image{
		id = iid, width = w, height = h, frames = frames[:],
	})
	if !ok do delete(px)
	return px
}

_pixel_view :: proc() -> ^Composer_View {
	cv := new(Composer_View)
	_test_view(cv)
	return cv
}

_pixel_close :: proc(cv: ^Composer_View) {
	layer.layer_pool_destroy(&cv.pipe.layer_pool)
	free(cv)
}

_pixel_want :: proc(s: ^sess_feat.Terminal_Session, sid: u16, rect: [4]f32) -> [1]App_Layer_Want {
	return {App_Layer_Want{key = {rawptr(s), sid}, rect = rect}}
}

@test
test_app_pixels_upload_on_new_version_only :: proc(t: ^testing.T) {
	h := _pixel_hooks_install()
	defer _pixel_hooks_restore(h)
	cv := _pixel_view(); defer _pixel_close(cv)
	s := _pixel_session(1, 7, .Contain); defer sess_feat.session_destroy(s)
	px := _pixel_mirror(s, 7, 2, 2); defer delete(px)
	want := _pixel_want(s, 1, {0, 0, 100, 100})

	composer_view_sync_app_layers(cv, want[:])
	testing.expect_value(t, _pixel_writes, 1)
	testing.expect_value(t, _creates, 1)
	testing.expect_value(t, _pixel_write_w, 2)

	px2 := _pixel_mirror(s, 7, 2, 2); defer delete(px2)
	composer_view_sync_app_layers(cv, want[:])
	testing.expect_value(t, _pixel_writes, 2)
	testing.expect_value(t, _creates, 1)
	testing.expect(t, want[0].layer_id == APP_LAYER_ID_FIRST && !want[0].fallback, "a bound image owns its app layer")
}

@test
test_app_pixels_idle_ten_frames_have_no_write_or_damage :: proc(t: ^testing.T) {
	h := _pixel_hooks_install()
	defer _pixel_hooks_restore(h)
	cv := _pixel_view(); defer _pixel_close(cv)
	s := _pixel_session(1, 7, .Contain); defer sess_feat.session_destroy(s)
	px := _pixel_mirror(s, 7, 2, 2); defer delete(px)
	want := _pixel_want(s, 1, {0, 0, 100, 100})

	composer_view_sync_app_layers(cv, want[:])
	scheduler.scheduler_frame_done(&cv.sched)
	testing.expect_value(t, _pixel_writes, 1)
	for i in 0 ..< 10 {
		composer_view_sync_app_layers(cv, want[:])
		needs, _ := scheduler.scheduler_needs_frame(&cv.sched, u64(i))
		testing.expect(t, !needs, "an unchanged image must not request a frame")
		testing.expect_value(t, _pixel_writes, 1)
		testing.expect_value(t, cv.sched.damage_id_count, 0)
	}
}

@test
test_app_pixels_flood_versions_rewrite_in_place :: proc(t: ^testing.T) {
	h := _pixel_hooks_install()
	defer _pixel_hooks_restore(h)
	cv := _pixel_view(); defer _pixel_close(cv)
	s := _pixel_session(1, 7, .Stretch); defer sess_feat.session_destroy(s)
	want := _pixel_want(s, 1, {0, 0, 100, 100})

	for i in 0 ..< 60 {
		px := _pixel_mirror(s, 7, 2, 2)
		composer_view_sync_app_layers(cv, want[:])
		delete(px)
	}
	testing.expect_value(t, _pixel_writes, 60)
	testing.expect_value(t, _creates, 1)
	testing.expect_value(t, _destroys, 0)
	l := layer.layer_pool_get(&cv.pipe.layer_pool, APP_LAYER_ID_FIRST)
	testing.expect(t, l != nil && l.texture == _pixel_write_tex, "every upload targets the same layer texture")
}

@test
test_app_pixels_bucket_resize_uploads_on_the_same_frame :: proc(t: ^testing.T) {
	h := _pixel_hooks_install()
	defer _pixel_hooks_restore(h)
	cv := _pixel_view(); defer _pixel_close(cv)
	s := _pixel_session(1, 7, .Stretch); defer sess_feat.session_destroy(s)
	px := _pixel_mirror(s, 7, 2, 2); defer delete(px)
	want := _pixel_want(s, 1, {0, 0, 100, 100})

	composer_view_sync_app_layers(cv, want[:])
	testing.expect_value(t, _pixel_writes, 1)
	testing.expect_value(t, _creates, 1)
	want[0].rect = {0, 0, 300, 300}
	composer_view_sync_app_layers(cv, want[:])
	testing.expect_value(t, _creates, 2)
	testing.expect_value(t, _pixel_writes, 2)
	testing.expect(t, scheduler.scheduler_damage_has(&cv.sched, APP_LAYER_ID_FIRST), "reallocated layer is damaged in the same frame")
	testing.expect(t, !scheduler.scheduler_damage_has(&cv.sched, TERMINAL_LAYER_ID), "app upload must not damage the terminal layer")
}

@test
test_app_pixels_hidden_waits_then_uploads_once_visible :: proc(t: ^testing.T) {
	h := _pixel_hooks_install()
	defer _pixel_hooks_restore(h)
	cv := _pixel_view(); defer _pixel_close(cv)
	s := _pixel_session(1, 7, .Contain); defer sess_feat.session_destroy(s)
	px := _pixel_mirror(s, 7, 2, 2); defer delete(px)
	want := _pixel_want(s, 1, {0, 0, 100, 100})

	composer_view_sync_app_layers(cv, want[:], false)
	testing.expect_value(t, _pixel_writes, 0)
	testing.expect_value(t, cv.sched.damage_id_count, 0)
	composer_view_sync_app_layers(cv, want[:])
	testing.expect_value(t, _pixel_writes, 1)
	testing.expect(t, scheduler.scheduler_damage_has(&cv.sched, APP_LAYER_ID_FIRST), "visible upload marks only its app layer")
	testing.expect(t, !scheduler.scheduler_damage_has(&cv.sched, TERMINAL_LAYER_ID), "visible upload leaves the terminal untouched")
	testing.expect_value(t, cv.sched.damage_id_count, 1)
}

@test
test_app_layer_fit_rect_modes :: proc(t: ^testing.T) {
	dest := [4]f32{0, 0, 100, 100}
	contain_d, contain_s := app_layer_fit_rect(dest, 200, 100, .Contain)
	testing.expect(t, contain_d == [4]f32{0, 25, 100, 50}, "Contain letterboxes without stretching")
	testing.expect(t, contain_s == [4]f32{0, 0, 200, 100}, "Contain uses the whole image")
	cover_d, cover_s := app_layer_fit_rect(dest, 200, 100, .Cover)
	testing.expect(t, cover_d == dest, "Cover fills the dest rect")
	testing.expect(t, cover_s == [4]f32{50, 0, 100, 100}, "Cover crops the image centrally")
	stretch_d, stretch_s := app_layer_fit_rect(dest, 200, 100, .Stretch)
	testing.expect(t, stretch_d == dest && stretch_s == [4]f32{0, 0, 200, 100}, "Stretch maps the whole image to dest")
	native_d, native_s := app_layer_fit_rect(dest, 200, 100, .Native)
	testing.expect(t, native_d == [4]f32{0, 0, 100, 100} && native_s == [4]f32{0, 0, 100, 100}, "Native anchors 1:1 pixels top-left")
	empty_d, empty_s := app_layer_fit_rect(dest, 0, 100, .Contain)
	testing.expect(t, empty_d == [4]f32{} && empty_s == [4]f32{}, "an empty image has no rect")
}
