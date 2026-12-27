package render_terminal

// Cutout: makes a part of a layer transparent again, so that a pane without a background of
// its own hides what panes below it drew in the same layer.

import contract "../../../../packages/composer/backend"

CUTOUT_WGSL :: #load("cutout.wgsl", string)

@(private)
_create_cutout_pipeline :: proc(device: contract.Gpu_Device, format: contract.Gpu_Format) -> contract.Gpu_RenderPipeline {
	shader := contract.create_shader_module(device, CUTOUT_WGSL)
	if rawptr(shader) == nil do return {}
	defer contract.destroy_shader_module(shader)
	return contract.create_render_pipeline(device, shader, "vs_main", shader, "fs_main", nil, format, .Opaque, .Triangle_List)
}

// terminal_cutout_scissor is the whole pixels of rect that are on a target of target_w by
// target_h. False when there are none.
terminal_cutout_scissor :: proc "contextless" (rect: [4]f32, target_w, target_h: f32) -> (x, y, w, h: u32, ok: bool) {
	x0, y0 := clamp(rect[0], 0, target_w), clamp(rect[1], 0, target_h)
	x1, y1 := clamp(rect[0] + rect[2], 0, target_w), clamp(rect[1] + rect[3], 0, target_h)
	x, y = u32(x0 + 0.5), u32(y0 + 0.5)
	right, bottom := u32(x1 + 0.5), u32(y1 + 0.5)
	if right <= x || bottom <= y do return 0, 0, 0, 0, false
	return x, y, right - x, bottom - y, true
}

// terminal_cutout_encode clears rects, in pixels of view, and keeps the rest of view.
terminal_cutout_encode :: proc(
	p: ^Terminal_Pipelines,
	enc: contract.Gpu_CommandEncoder,
	view: contract.Gpu_TextureView,
	rects: [][4]f32,
	target_w, target_h: f32,
) {
	if p == nil || !p.available do return
	pass := contract.begin_render_pass(enc, view, {}, .Load)
	if rawptr(pass) == nil do return
	defer contract.end_render_pass(pass)
	contract.render_set_pipeline(pass, p.cutout_pipeline)
	for rect in rects {
		x, y, w, h := terminal_cutout_scissor(rect, target_w, target_h) or_continue
		contract.render_set_scissor_rect(pass, x, y, w, h)
		contract.render_draw(pass, 3, 1)
	}
}
