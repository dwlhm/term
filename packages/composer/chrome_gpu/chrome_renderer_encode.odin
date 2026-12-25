package chrome_gpu

import "core:math"

import contract "../../../src/core/render/contract"
import atlas "../../../src/core/render/atlas"
import "../../ui/draw_list"
import "surface"
import "batch"
import "sdf"

// chrome_renderer_encode encodes UI draw list commands onto a caller-provided CommandEncoder.
// A later command covers an earlier one, whatever their kinds.
chrome_renderer_encode :: proc(
	r: ^Chrome_Renderer,
	encoder: contract.Gpu_CommandEncoder,
	dl: ^draw_list.Ui_Draw_List,
	target: contract.Gpu_TextureView,
	load_op: contract.Gpu_Load_Op = .Clear,
) -> bool {
	if r == nil || !r.available || rawptr(encoder) == nil || dl == nil do return false

	target_view := target
	if rawptr(target_view) == nil {
		if !surface.chrome_surface_ensure_texture(&r.surface, r.device) do return false
		target_view = r.surface.view
	}
	if rawptr(target_view) == nil do return false

	_build_runs(r, dl)
	defer _release_runs(r)
	sdf.chrome_sdf_flush(&r.sdf)
	batch.chrome_batch_flush(&r.batch)

	clear_col: [4]f64 = {0.0, 0.0, 0.0, 0.0}
	pass := contract.begin_render_pass(encoder, target_view, clear_col, load_op)
	if rawptr(pass) == nil do return false
	for run in r.runs {
		contract.render_set_scissor_rect(pass, run.scissor[0], run.scissor[1], run.scissor[2], run.scissor[3])
		switch run.kind {
		case .Shapes:
			sdf.chrome_sdf_draw(&r.sdf, pass, run.first, run.count, run.image)
		case .Text:
			batch.chrome_batch_draw(&r.batch, pass, run.first, run.count)
		}
	}
	contract.end_render_pass(pass)

	// Surface is now clean and hash reflects the encoded draw list
	r.last_dl_hash = draw_list.ui_draw_list_hash(dl, f32(r.width), f32(r.height))
	r.has_dl_hash = true
	surface.chrome_surface_mark_dirty(&r.surface, false)
	return true
}

// _build_runs turns the commands into shapes and glyph quads, and into the runs that draw them in order.
@(private = "file")
_build_runs :: proc(r: ^Chrome_Renderer, dl: ^draw_list.Ui_Draw_List) {
	screen_sz := [2]f32{f32(r.width), f32(r.height)}
	batch.chrome_batch_set_screen_size(&r.batch, screen_sz[0], screen_sz[1])
	batch.chrome_batch_clear(&r.batch)
	sdf.chrome_sdf_pipeline_reset(&r.sdf)
	clear(&r.runs)

	for cmd in dl.commands {
		scissor, visible := _scissor_of(cmd.clip_rect, r.width, r.height)
		if !visible do continue

		params := sdf.Sdf_Params{
			screen_size  = screen_sz,
			rect_pos     = {cmd.rect[0], cmd.rect[1]},
			rect_size    = {cmd.rect[2], cmd.rect[3]},
			radius       = cmd.radius,
			color        = cmd.color,
			border_color = cmd.border_color,
		}
		switch cmd.kind {
		case .Rect:
			params.radius = 0.0
			_push_shape(r, params, scissor)
		case .Rounded_Rect:
			_push_shape(r, params, scissor)
		case .Border:
			params.border_width = cmd.border_width if (cmd.border_width > 0.0 || cmd.border_width <= -997.0) else 1.0
			_push_shape(r, params, scissor)
		case .Shadow:
			params.border_width = -(cmd.border_color[0] if cmd.border_color[0] > 0.0 else 14.0)
			_push_shape(r, params, scissor)
		case .Image:
			if cmd.rect[2] <= 0.0 || cmd.rect[3] <= 0.0 do continue
			params.border_width = sdf.SDF_IMAGE
			params.border_color = cmd.uv
			_push_image(r, params, scissor, cmd.image.key)
		case .Text_Run, .Icon:
			first := r.batch.active_count
			_push_text(r, cmd)
			_extend_run(r, .Text, scissor, 0, nil, first, r.batch.active_count - first)
		}
	}
}

@(private = "file")
_release_runs :: proc(r: ^Chrome_Renderer) {
	for run in r.runs {
		if rawptr(run.image) != nil do contract.destroy_bind_group(run.image)
	}
	clear(&r.runs)
}

// _scissor_of returns the target's pixels that clip_rect touches; false when there are none.
@(private = "file")
_scissor_of :: proc "contextless" (clip_rect: [4]f32, width, height: u32) -> (scissor: [4]u32, visible: bool) {
	if clip_rect == {} do return {0, 0, width, height}, true
	x0 := clamp(math.floor(clip_rect[0]), 0, f32(width))
	y0 := clamp(math.floor(clip_rect[1]), 0, f32(height))
	x1 := clamp(math.ceil(clip_rect[2]), 0, f32(width))
	y1 := clamp(math.ceil(clip_rect[3]), 0, f32(height))
	if clip_rect[2] <= clip_rect[0] || clip_rect[3] <= clip_rect[1] || x1 <= x0 || y1 <= y0 do return {}, false
	return {u32(x0), u32(y0), u32(x1 - x0), u32(y1 - y0)}, true
}

// _run_continues reports whether the last run can also draw commands of this state.
@(private = "file")
_run_continues :: proc(r: ^Chrome_Renderer, kind: Chrome_Run_Kind, scissor: [4]u32, image_key: u64) -> bool {
	if len(r.runs) == 0 do return false
	last := r.runs[len(r.runs) - 1]
	return last.kind == kind && last.scissor == scissor && last.image_key == image_key
}

@(private = "file")
_extend_run :: proc(
	r: ^Chrome_Renderer,
	kind: Chrome_Run_Kind,
	scissor: [4]u32,
	image_key: u64,
	image: contract.Gpu_BindGroup,
	first, count: u32,
) {
	if count == 0 do return
	if _run_continues(r, kind, scissor, image_key) {
		r.runs[len(r.runs) - 1].count += count
		return
	}
	append(&r.runs, Chrome_Run{kind = kind, scissor = scissor, image_key = image_key, image = image, first = first, count = count})
}

@(private = "file")
_push_shape :: proc(r: ^Chrome_Renderer, params: sdf.Sdf_Params, scissor: [4]u32) {
	first := u32(r.sdf.instance_count)
	if !sdf.chrome_sdf_push(&r.sdf, params) do return
	_extend_run(r, .Shapes, scissor, 0, nil, first, 1)
}

@(private = "file")
_push_image :: proc(r: ^Chrome_Renderer, params: sdf.Sdf_Params, scissor: [4]u32, key: u64) {
	image: contract.Gpu_BindGroup
	if !_run_continues(r, .Shapes, scissor, key) {
		if r.images.view == nil do return
		image = sdf.chrome_sdf_image_group(&r.sdf, r.images.view(r.images.ctx, key))
		if rawptr(image) == nil do return
	}
	first := u32(r.sdf.instance_count)
	if !sdf.chrome_sdf_push(&r.sdf, params) {
		if rawptr(image) != nil do contract.destroy_bind_group(image)
		return
	}
	_extend_run(r, .Shapes, scissor, key, image, first, 1)
}

@(private = "file")
_push_text :: proc(r: ^Chrome_Renderer, cmd: draw_list.Ui_Draw_Cmd) {
	if len(cmd.text) == 0 || cmd.rect[2] <= 0.0 || cmd.rect[3] <= 0.0 do return

	cell_w := max(r.atlas_cell_w, 1.0)
	cell_h := max(r.atlas_cell_h, 1.0)
	gh := cmd.rect[3]
	scale := gh / cell_h
	fallback_gw := max(gh * (cell_w / cell_h), 4.0)
	pen_x := cmd.rect[0]
	max_x := cmd.rect[0] + cmd.rect[2]
	is_bold := cmd.border_width > 0.0
	for ch in cmd.text {
		slot, ok := atlas.atlas_lookup_pinned_slot(ch)
		adv := fallback_gw
		quad_w := fallback_gw
		u0, v0, u1, v1: f32
		if ok {
			if r.atlas_slots != nil && r.atlas_slots[slot].valid {
				info := r.atlas_slots[slot]
				adv = max(info.advance * scale, 1.0)
				quad_w = max(info.draw_w * scale, 1.0)
				u0, v0, u1, v1 = info.u0, info.v0, info.u1, info.v1
			} else {
				u0, v0, u1, v1 = atlas.atlas_slot_uv(slot, cell_w, cell_h)
			}
		}
		// 0.5 px slack: pen_x accumulates per glyph, so a run measured as
		// sum(advance) must not lose its last glyph to float rounding.
		if pen_x + adv > max_x + 0.5 do break
		if ch > ' ' && ok {
			if is_bold {
				v0 = -(v0 + 2.0)
				v1 = -(v1 + 2.0)
			}
			batch.chrome_batch_push_uv_quad(
				&r.batch,
				{pen_x, cmd.rect[1], quad_w, gh},
				{u0, v0, u1, v1},
				cmd.color,
			)
		}
		pen_x += adv
	}
}

// chrome_renderer_render draws the commands into target, or the off-screen texture when it is nil.
// Nothing is drawn while the surface is clean.
chrome_renderer_render :: proc(
	r: ^Chrome_Renderer,
	dl: ^draw_list.Ui_Draw_List,
	target: contract.Gpu_TextureView,
) -> bool {
	if r == nil || !r.available || dl == nil do return false
	if !surface.chrome_surface_is_dirty(&r.surface) do return true

	encoder := contract.create_command_encoder(r.device)
	if rawptr(encoder) == nil do return false
	defer contract.release_command_encoder(encoder)

	if !chrome_renderer_encode(r, encoder, dl, target, .Clear) {
		return false
	}

	cmd_buf := contract.finish_command_buffer(encoder)
	if cmd_buf != nil {
		contract.submit(r.queue, cmd_buf)
		contract.release_command_buffer(cmd_buf)
	}
	return true
}
