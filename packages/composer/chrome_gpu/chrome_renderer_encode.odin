package chrome_gpu

import contract "../../../src/core/render/contract"
import atlas "../../../src/core/render/atlas"
import "../../ui/draw_list"
import "surface"
import "batch"
import "sdf"

// chrome_renderer_encode encodes UI draw list commands onto a caller-provided CommandEncoder.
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

	r.redraw_count += 1

	clear_col: [4]f64 = {0.0, 0.0, 0.0, 0.0}
	pass := contract.begin_render_pass(encoder, target_view, clear_col, load_op)
	if rawptr(pass) == nil do return false

	screen_sz := [2]f32{f32(r.width), f32(r.height)}
	batch.chrome_batch_set_screen_size(&r.batch, screen_sz[0], screen_sz[1])
	batch.chrome_batch_clear(&r.batch)
	sdf.chrome_sdf_pipeline_reset(&r.sdf)

	// Check if draw list contains any SDF-specific primitives (.Rounded_Rect, .Border, .Shadow).
	// If none exist, flat .Rect commands go directly through Strategy 2 (Chrome_Batch);
	// otherwise .Rect stays in Strategy 3 (SDF) to preserve exact back-to-front painter's order
	// with .Rounded_Rect modals while Strategy 2 batches all foreground .Text_Run / .Icon quads.
	has_sdf_shapes := false
	for cmd in dl.commands {
		if cmd.kind == .Rounded_Rect || cmd.kind == .Border || cmd.kind == .Shadow {
			has_sdf_shapes = true
			break
		}
	}

	cell_w := max(r.atlas_cell_w, 1.0)
	cell_h := max(r.atlas_cell_h, 1.0)
	glyph_aspect := cell_w / cell_h

	for cmd in dl.commands {
		switch cmd.kind {
		case .Rect:
			if !has_sdf_shapes {
				batch.chrome_batch_push_quad(&r.batch, cmd.rect, cmd.color)
			} else {
				params := sdf.Sdf_Params{
					screen_size  = screen_sz,
					rect_pos     = {cmd.rect[0], cmd.rect[1]},
					rect_size    = {cmd.rect[2], cmd.rect[3]},
					radius       = 0.0,
					border_width = 0.0,
					color        = cmd.color,
					border_color = cmd.border_color,
				}
				sdf.chrome_sdf_draw(&r.sdf, pass, &params)
			}

		case .Rounded_Rect:
			params := sdf.Sdf_Params{
				screen_size  = screen_sz,
				rect_pos     = {cmd.rect[0], cmd.rect[1]},
				rect_size    = {cmd.rect[2], cmd.rect[3]},
				radius       = cmd.radius,
				border_width = 0.0,
				color        = cmd.color,
				border_color = cmd.border_color,
			}
			sdf.chrome_sdf_draw(&r.sdf, pass, &params)

		case .Border:
			bw: f32 = cmd.border_width if (cmd.border_width > 0.0 || cmd.border_width <= -997.0) else 1.0
			params := sdf.Sdf_Params{
				screen_size  = screen_sz,
				rect_pos     = {cmd.rect[0], cmd.rect[1]},
				rect_size    = {cmd.rect[2], cmd.rect[3]},
				radius       = cmd.radius,
				border_width = bw,
				color        = cmd.color,
				border_color = cmd.border_color,
			}
			sdf.chrome_sdf_draw(&r.sdf, pass, &params)

		case .Shadow:
			blur_r: f32 = 14.0
			if cmd.border_color[0] > 0.0 {
				blur_r = cmd.border_color[0]
			}
			params := sdf.Sdf_Params{
				screen_size  = screen_sz,
				rect_pos     = {cmd.rect[0], cmd.rect[1]},
				rect_size    = {cmd.rect[2], cmd.rect[3]},
				radius       = cmd.radius,
				border_width = -blur_r,
				color        = cmd.color,
				border_color = cmd.border_color,
			}
			sdf.chrome_sdf_draw(&r.sdf, pass, &params)

		case .Text_Run, .Icon:
			if len(cmd.text) > 0 && cmd.rect[2] > 0.0 && cmd.rect[3] > 0.0 {
				gh := cmd.rect[3]
				scale := gh / cell_h
				fallback_gw := max(gh * glyph_aspect, 4.0)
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
		}
	}

	if r.sdf.instance_count > 0 {
		sdf.chrome_sdf_flush_and_draw(&r.sdf, pass)
	}
	if r.batch.active_count > 0 {
		batch.chrome_batch_flush(&r.batch)
		batch.chrome_batch_draw(&r.batch, pass)
	}

	if has_sdf_shapes {
		r.active_strat = 3
	} else {
		r.active_strat = 2
	}

	contract.end_render_pass(pass)
	// Surface is now clean and hash reflects the encoded draw list
	r.last_dl_hash = draw_list.ui_draw_list_hash(dl, f32(r.width), f32(r.height))
	r.has_dl_hash = true
	surface.chrome_surface_mark_dirty(&r.surface, false)
	return true
}

// chrome_renderer_render executes UI draw list commands using the 3 strategies.
// When r.surface.is_dirty is false (Strategy 1), re-rasterization is skipped entirely.
// When dirty, commands are rendered into target (or cached surface) via Strategy 2 & Strategy 3.
chrome_renderer_render :: proc(
	r: ^Chrome_Renderer,
	dl: ^draw_list.Ui_Draw_List,
	target: contract.Gpu_TextureView,
) -> bool {
	if r == nil || !r.available || dl == nil do return false

	// Strategy 1: Check if surface is clean
	if !surface.chrome_surface_is_dirty(&r.surface) {
		r.cached_frames += 1
		r.active_strat = 1
		// Retained cache hit: zero redraw overhead
		return true
	}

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
