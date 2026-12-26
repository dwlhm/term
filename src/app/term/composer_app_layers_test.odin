package term

import "core:testing"

import contract "../../../packages/composer/backend"
import layer "../../../packages/composer/layer"
import scheduler "../../../packages/composer/scheduler"
import chrome_splits "../../../packages/ui/splits"
import core_terminal "../../../packages/vt"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"

_mock_device: contract.Gpu_Device = contract.Gpu_Device(rawptr(uintptr(0xB000)))
_tex_id, _view_id: uintptr = 0x6000, 0x7000
_creates, _destroys: int

_mock_create_texture :: proc(
	device: contract.Gpu_Device,
	width, height: u32,
	format: contract.Gpu_Format,
	usage: contract.Gpu_Texture_Usage,
) -> contract.Gpu_Texture {
	_creates += 1
	_tex_id += 1
	return contract.Gpu_Texture(rawptr(_tex_id))
}

_mock_create_view :: proc(texture: contract.Gpu_Texture) -> contract.Gpu_TextureView {
	_view_id += 1
	return contract.Gpu_TextureView(rawptr(_view_id))
}

_mock_destroy_texture :: proc(texture: contract.Gpu_Texture) {
	_destroys += 1
}

_mock_destroy_view :: proc(view: contract.Gpu_TextureView) {}

_install_hooks :: proc() {
	contract.create_texture = _mock_create_texture
	contract.create_texture_view = _mock_create_view
	contract.destroy_texture = _mock_destroy_texture
	contract.destroy_texture_view = _mock_destroy_view
}

Create_Texture_Proc :: proc(device: contract.Gpu_Device, width, height: u32, format: contract.Gpu_Format, usage: contract.Gpu_Texture_Usage) -> contract.Gpu_Texture
Create_View_Proc :: proc(texture: contract.Gpu_Texture) -> contract.Gpu_TextureView
Destroy_Texture_Proc :: proc(texture: contract.Gpu_Texture)
Destroy_View_Proc :: proc(view: contract.Gpu_TextureView)

_restore_hooks :: proc(c: Create_Texture_Proc, v: Create_View_Proc, dt: Destroy_Texture_Proc, dv: Destroy_View_Proc) {
	contract.create_texture = c
	contract.create_texture_view = v
	contract.destroy_texture = dt
	contract.destroy_texture_view = dv
}

_test_view :: proc(cv: ^Composer_View) {
	cv^ = {}
	cv.pipe.available = true
	cv.pipe.device = _mock_device
	cv.screen_w, cv.screen_h = 800, 600
	layer.layer_pool_init(&cv.pipe.layer_pool, .BGRA8_Unorm)
	scheduler.scheduler_init(&cv.sched)
}

_new_session :: proc(sid: u16, visible: bool, image: u32) -> ^sess_feat.Terminal_Session {
	s := new(sess_feat.Terminal_Session)
	append(&s.term.surfaces, core_terminal.Terminal_Surface{id = sid, visible = visible, image_id = image})
	return s
}

_add_surface :: proc(s: ^sess_feat.Terminal_Session, sid: u16, visible: bool, image: u32) {
	append(&s.term.surfaces, core_terminal.Terminal_Surface{id = sid, visible = visible, image_id = image})
}

_free_session :: proc(s: ^sess_feat.Terminal_Session) {
	delete(s.term.surfaces)
	free(s)
}

_add_leaf :: proc(tree: ^chrome_splits.Split_Node, pane_id: u32) {
	leaf := tree
	for leaf.kind != .Leaf do leaf = leaf.right
	chrome_splits.split_node_split(leaf, .Horizontal, 0.5, pane_id, context.temp_allocator)
}

@test
test_app_layer_wants_only_active_tab_visible_image_and_padded_rect :: proc(t: ^testing.T) {
	mux: mux_feat.Multiplexer
	mux_feat.multiplexer_init(&mux, {})
	defer delete(mux.panes)

	s1 := _new_session(5, true, 7)
	_add_surface(s1, 9, true, 7)
	s2 := _new_session(6, true, 7)
	s3 := _new_session(7, false, 7)
	s4 := _new_session(8, true, 7)
	defer {
		_free_session(s1); _free_session(s2); _free_session(s3); _free_session(s4)
	}

	root := mux_feat.multiplexer_add_terminal_pane(&mux, s1, 0)
	mux_feat.multiplexer_get_pane(&mux, root).rect = {0, 0, 400, 600}
	tiled := mux_feat.multiplexer_add_terminal_pane(&mux, s1, 5)
	mux_feat.multiplexer_get_pane(&mux, tiled).rect = {0, 0, 100, 200}
	hidden := mux_feat.multiplexer_add_terminal_pane(&mux, s3, 7)
	mux_feat.multiplexer_get_pane(&mux, hidden).rect = {0, 0, 100, 200}
	small := mux_feat.multiplexer_add_terminal_pane(&mux, s4, 8)
	mux_feat.multiplexer_get_pane(&mux, small).rect = {0, 0, 1, 50}
	inactive := mux_feat.multiplexer_add_terminal_pane(&mux, s2, 6)
	mux_feat.multiplexer_get_pane(&mux, inactive).rect = {0, 0, 100, 200}
	popup := mux_feat.multiplexer_add_terminal_pane(&mux, s1, 9)
	pop := mux_feat.multiplexer_get_pane(&mux, popup)
	pop.is_floating, pop.z, pop.rect = true, 3, {100, 100, 200, 100}

	tree := chrome_splits.split_node_create_leaf(root, context.temp_allocator)
	_add_leaf(tree, tiled)
	_add_leaf(tree, hidden)
	_add_leaf(tree, small)

	wants: [8]App_Layer_Want
	n := composer_view_build_app_layer_wants(mux.panes[:], tree, wants[:])
	testing.expect_value(t, n, 2)
	testing.expect_value(t, wants[0].pane_id, tiled)
	testing.expect_value(t, wants[1].pane_id, popup)
	testing.expect(t, wants[0].rect[2] == 100 && wants[1].rect[3] == 100, "padded rect must be kept")
}

@test
test_ten_wants_keep_eight_highest_z_and_mark_two_fallback :: proc(t: ^testing.T) {
	old_c, old_v, old_dt, old_dv := contract.create_texture, contract.create_texture_view, contract.destroy_texture, contract.destroy_texture_view
	defer _restore_hooks(old_c, old_v, old_dt, old_dv)
	_install_hooks(); _creates, _destroys = 0, 0

	cv: Composer_View
	_test_view(&cv)
	defer layer.layer_pool_destroy(&cv.pipe.layer_pool)

	sessions: [10]^sess_feat.Terminal_Session
	for i in 0 ..< 10 do sessions[i] = _new_session(u16(i + 1), true, 7)
	defer {
		for s in sessions do _free_session(s)
	}

	wants: [10]App_Layer_Want
	for i in 0 ..< 10 {
		wants[i] = App_Layer_Want{
			key = {rawptr(sessions[i]), u16(i + 1)}, pane_order = i,
			rect = {0, 0, 100, 100}, z = 10 - i, floating = i >= 5,
		}
	}
	composer_view_sync_app_layers(&cv, wants[:])

	fallbacks := 0
	for i in 0 ..< 10 {
		if wants[i].fallback {
			fallbacks += 1
			testing.expect(t, wants[i].layer_id == 0, "fallback must not own a layer")
			testing.expect(t, wants[i].z <= 2, "only the two lowest z may fall back")
			continue
		}
		testing.expect(t, wants[i].layer_id >= APP_LAYER_ID_FIRST && wants[i].layer_id <= APP_LAYER_ID_LAST, "id must be in app range")
		l := layer.layer_pool_get(&cv.pipe.layer_pool, wants[i].layer_id)
		testing.expect(t, l != nil && l.kind == .Pixel_Buffer && l.format == .RGBA8_Unorm, "app layer must be RGBA8 pixel buffer")
	}
	testing.expect_value(t, fallbacks, 2)
	testing.expect_value(t, layer.layer_pool_active_count(&cv.pipe.layer_pool), 8)
}

@test
test_disappearing_want_releases_its_layer :: proc(t: ^testing.T) {
	old_c, old_v, old_dt, old_dv := contract.create_texture, contract.create_texture_view, contract.destroy_texture, contract.destroy_texture_view
	defer _restore_hooks(old_c, old_v, old_dt, old_dv)
	_install_hooks()
	_creates, _destroys = 0, 0

	cv: Composer_View
	_test_view(&cv)
	defer layer.layer_pool_destroy(&cv.pipe.layer_pool)
	s := _new_session(1, true, 7)
	defer _free_session(s)

	wants := [1]App_Layer_Want{{key = {rawptr(s), 1}, rect = {0, 0, 100, 100}}}
	composer_view_sync_app_layers(&cv, wants[:])
	testing.expect_value(t, _creates, 1)
	testing.expect_value(t, _destroys, 0)

	composer_view_sync_app_layers(&cv, wants[:0])
	testing.expect_value(t, _destroys, 1)
	testing.expect(t, layer.layer_pool_get(&cv.pipe.layer_pool, APP_LAYER_ID_FIRST) == nil, "want removal must release the layer")
}

