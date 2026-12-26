package term

import "core:testing"

import contract "../../../packages/composer/backend"
import snapshot "../../core/render/snapshot"
import composer "../../../packages/composer"
import tabs_feat "../../features/tabs"

@(private = "file")
_HANDLE :: rawptr(uintptr(0xA000))

@(private = "file")
_AREA :: composer.Composer_Rect{0, 40, 1024, 700}

@(private = "file")
_Hooks :: struct {
	create_texture:     type_of(contract.create_texture),
	create_view:        type_of(contract.create_texture_view),
	destroy_texture:    type_of(contract.destroy_texture),
	destroy_view:       type_of(contract.destroy_texture_view),
	create_buffer:      type_of(contract.create_buffer),
	destroy_buffer:     type_of(contract.destroy_buffer),
	write_buffer:       type_of(contract.write_buffer),
	create_bind_group:  type_of(contract.create_bind_group),
	destroy_bind_group: type_of(contract.destroy_bind_group),
	begin_pass:         type_of(contract.begin_render_pass),
	end_pass:           type_of(contract.end_render_pass),
	set_pipeline:       type_of(contract.render_set_pipeline),
	set_bind_group:     type_of(contract.render_set_bind_group),
	draw:               type_of(contract.render_draw),
}

@(private = "file")
_hooks_install :: proc() -> _Hooks {
	h := _Hooks{
		contract.create_texture, contract.create_texture_view, contract.destroy_texture, contract.destroy_texture_view,
		contract.create_buffer, contract.destroy_buffer, contract.write_buffer,
		contract.create_bind_group, contract.destroy_bind_group,
		contract.begin_render_pass, contract.end_render_pass,
		contract.render_set_pipeline, contract.render_set_bind_group, contract.render_draw,
	}
	_install_hooks()
	contract.create_buffer = proc(device: contract.Gpu_Device, size: u64, usage: contract.Gpu_Buffer_Usage, mapped: bool) -> contract.Gpu_Buffer {
		return contract.Gpu_Buffer(_HANDLE)
	}
	contract.destroy_buffer = proc(buffer: contract.Gpu_Buffer) {}
	contract.write_buffer = _mock_write_buffer
	contract.create_bind_group = _mock_bind_group
	contract.destroy_bind_group = proc(group: contract.Gpu_BindGroup) {}
	contract.begin_render_pass = proc(enc: contract.Gpu_CommandEncoder, view: contract.Gpu_TextureView, clear: [4]f64, op: contract.Gpu_Load_Op) -> contract.Gpu_RenderPassEncoder {
		return contract.Gpu_RenderPassEncoder(_HANDLE)
	}
	contract.end_render_pass = proc(pass: contract.Gpu_RenderPassEncoder) {}
	contract.render_set_pipeline = proc(pass: contract.Gpu_RenderPassEncoder, p: contract.Gpu_RenderPipeline) {}
	contract.render_set_bind_group = proc(pass: contract.Gpu_RenderPassEncoder, index: u32, group: contract.Gpu_BindGroup) {}
	contract.render_draw = proc(pass: contract.Gpu_RenderPassEncoder, vertices, instances: u32) {}
	return h
}

@(private = "file")
_hooks_restore :: proc(h: _Hooks) {
	_restore_hooks(h.create_texture, h.create_view, h.destroy_texture, h.destroy_view)
	contract.create_buffer, contract.destroy_buffer, contract.write_buffer = h.create_buffer, h.destroy_buffer, h.write_buffer
	contract.create_bind_group, contract.destroy_bind_group = h.create_bind_group, h.destroy_bind_group
	contract.begin_render_pass, contract.end_render_pass = h.begin_pass, h.end_pass
	contract.render_set_pipeline, contract.render_set_bind_group, contract.render_draw = h.set_pipeline, h.set_bind_group, h.draw
}

@(private = "file")
_Fixture :: struct {
	cv:    ^Composer_View,
	tm:    tabs_feat.Tabs_Manager,
	layer: composer.Composer_Layer,
	tabs:  [3]u32,
}

@(private = "file")
_fixture_init :: proc(f: ^_Fixture) {
	f.cv = new(Composer_View)
	f.cv.snapshots.device = _mock_device
	f.cv.snapshots.next_stamp = 1
	f.cv.snapshots.available = true
	f.layer = {view = contract.Gpu_TextureView(_HANDLE), width = 1024, height = 768, version = 1}
	tabs_feat.tabs_manager_init(&f.tm)
	for &id, i in f.tabs do id, _ = tabs_feat.tabs_manager_create_tab(&f.tm, "t", u32(i + 1))
}

@(private = "file")
_fixture_destroy :: proc(f: ^_Fixture) {
	for &item in f.cv.snapshots.items do snapshot.snapshot_drop(&f.cv.snapshots, item.key)
	tabs_feat.tabs_manager_destroy(&f.tm)
	free(f.cv)
}

@(private = "file")
_frame :: proc(f: ^_Fixture, tab: int) {
	if tab >= 0 do tabs_feat.tabs_manager_select_tab(&f.tm, tab)
	composer_view_snapshot_tabs(f.cv, contract.Gpu_CommandEncoder(_HANDLE), &f.layer, &f.tm, _AREA)
}

@(private = "file")
_has :: proc(f: ^_Fixture, id: u32) -> bool {
	return snapshot.snapshot_get(&f.cv.snapshots, snapshot.Snapshot_Key(id)) != nil
}

@test
test_leaving_a_tab_keeps_its_last_picture :: proc(t: ^testing.T) {
	h := _hooks_install()
	defer _hooks_restore(h)
	f: _Fixture
	_fixture_init(&f)
	defer _fixture_destroy(&f)

	_frame(&f, 0)
	_frame(&f, 0)
	testing.expect(t, !_has(&f, f.tabs[0]), "a tab that stays active is not copied each frame")

	_frame(&f, 1)
	testing.expect(t, _has(&f, f.tabs[0]), "the tab that was left has a picture")
	testing.expect(t, !_has(&f, f.tabs[1]) && !_has(&f, f.tabs[2]))

	// Reordering moves indices, not ids: tab 1 is still the one drawn.
	stamp := f.cv.snapshots.next_stamp
	testing.expect(t, tabs_feat.tabs_manager_move_tab(&f.tm, 1, 0))
	_frame(&f, -1)
	testing.expect_value(t, f.cv.snapshots.next_stamp, stamp)
}

@test
test_closed_tab_loses_its_picture :: proc(t: ^testing.T) {
	h := _hooks_install()
	defer _hooks_restore(h)
	f: _Fixture
	_fixture_init(&f)
	defer _fixture_destroy(&f)

	_frame(&f, 0)
	_frame(&f, 1)
	testing.expect(t, _has(&f, f.tabs[0]))
	testing.expect(t, tabs_feat.tabs_manager_close_tab(&f.tm, 0))
	_frame(&f, -1)
	testing.expect(t, !_has(&f, f.tabs[0]), "a closed tab frees its picture")

	// Closing the active tab must not store a picture for it.
	testing.expect(t, tabs_feat.tabs_manager_close_tab(&f.tm, f.tm.active_idx))
	_frame(&f, -1)
	testing.expect_value(t, snapshot.snapshot_bytes(&f.cv.snapshots), u64(0))

	testing.expect(t, tabs_feat.tabs_manager_close_tab(&f.tm, 0))
	_frame(&f, -1)
	testing.expect_value(t, f.cv.drawn_tab.tab_id, u32(0))
}

@test
test_resized_layer_is_not_taken_for_the_old_tab :: proc(t: ^testing.T) {
	h := _hooks_install()
	defer _hooks_restore(h)
	f: _Fixture
	_fixture_init(&f)
	defer _fixture_destroy(&f)

	_frame(&f, 0)
	f.layer.version += 1 // a new, empty texture before the next tab is drawn
	_frame(&f, 1)
	testing.expect(t, !_has(&f, f.tabs[0]))
	_frame(&f, 2)
	testing.expect(t, _has(&f, f.tabs[1]), "the new texture is trusted once a tab is drawn in it")
}
