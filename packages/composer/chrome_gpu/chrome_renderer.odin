package chrome_gpu

// Chrome UI Pillar GPU Engine.
// Part of packages/composer/chrome_gpu.
//
// Features Dual 3-Strategy architecture:
//   Strategy 1: Cached Surface (`chrome_gpu/surface/`) — Zero redraw for retained chrome.
//   Strategy 2: Dynamic Primitive Batch (`chrome_gpu/batch/`) — Frame scratch buffer batching.
//   Strategy 3: SDF Vector Shader (`chrome_gpu/sdf/`) — Crisp rounded corners & vector outlines.
//
// Consumes declarative Ui_Draw_List from `packages/ui/draw_list` with ZERO reverse coupling.

import contract "../../../src/core/render/contract"
import atlas "../../../src/core/render/atlas"
import "../../ui/draw_list"
import "surface"
import "batch"
import "sdf"

Chrome_Renderer :: struct {
	device:        contract.Gpu_Device,
	queue:         contract.Gpu_Queue,
	format:        contract.Gpu_Format,
	width:         u32,
	height:        u32,
	surface:       surface.Chrome_Surface,       // Strategy 1: Cached Surface
	batch:         batch.Chrome_Batch,           // Strategy 2: Dynamic Primitive Batch
	sdf:           sdf.Chrome_Sdf_Pipeline,      // Strategy 3: SDF Vector Shader
	atlas_cell_w:  f32,
	atlas_cell_h:  f32,
	atlas_slots:   ^[atlas.ATLAS_SLOT_COUNT]atlas.Atlas_Slot,
	active_strat:  int,                          // 1: Cached, 2: Batch, 3: SDF
	redraw_count:  u64,
	cached_frames: u64,
	last_dl_hash:  u64,
	has_dl_hash:   bool,
	available:     bool,
}

chrome_renderer_init :: proc(
	r: ^Chrome_Renderer,
	device: contract.Gpu_Device,
	queue: contract.Gpu_Queue,
	width, height: u32,
	format: contract.Gpu_Format,
) -> bool {
	if r == nil || rawptr(device) == nil || rawptr(queue) == nil do return false

	r.device = device
	r.queue = queue
	r.format = format
	r.width = max(width, 1)
	r.height = max(height, 1)
	r.atlas_cell_w = 19.0
	r.atlas_cell_h = 43.0

	// Strategy 1: Initialize Cached Surface
	if !surface.chrome_surface_init(&r.surface, device, r.width, r.height, format) {
		return false
	}

	// Strategy 2: Initialize Dynamic Primitive Batch
	if !batch.chrome_batch_init(&r.batch, device, queue, batch.CHROME_BATCH_DEFAULT_CAPACITY, context.allocator, format) {
		surface.chrome_surface_destroy(&r.surface)
		return false
	}
	batch.chrome_batch_set_screen_size(&r.batch, f32(r.width), f32(r.height))

	// Strategy 3: Initialize SDF Vector Pipeline
	if !sdf.chrome_sdf_pipeline_init(&r.sdf, device, queue, format) {
		batch.chrome_batch_destroy(&r.batch)
		surface.chrome_surface_destroy(&r.surface)
		return false
	}

	r.available = true
	r.active_strat = 1
	r.last_dl_hash = 0
	r.has_dl_hash = false
	return true
}

chrome_renderer_set_atlas :: proc(
	r: ^Chrome_Renderer,
	atlas_view: contract.Gpu_TextureView,
	cell_w: f32 = 19.0,
	cell_h: f32 = 43.0,
	slots: ^[atlas.ATLAS_SLOT_COUNT]atlas.Atlas_Slot = nil,
) -> bool {
	if r == nil || !r.available do return false
	if cell_w > 0.0 do r.atlas_cell_w = cell_w
	if cell_h > 0.0 do r.atlas_cell_h = cell_h
	r.atlas_slots = slots
	r.has_dl_hash = false
	return batch.chrome_batch_set_atlas(&r.batch, atlas_view)
}

chrome_renderer_destroy :: proc(r: ^Chrome_Renderer) {
	if r == nil || !r.available do return

	sdf.chrome_sdf_pipeline_destroy(&r.sdf)
	batch.chrome_batch_destroy(&r.batch)
	surface.chrome_surface_destroy(&r.surface)

	r.available = false
}

chrome_renderer_set_viewport :: proc(r: ^Chrome_Renderer, width, height: u32) {
	if r == nil || !r.available do return
	r.width = max(width, 1)
	r.height = max(height, 1)
	batch.chrome_batch_set_screen_size(&r.batch, f32(r.width), f32(r.height))
}

chrome_renderer_resize :: proc(r: ^Chrome_Renderer, width, height: u32) -> bool {
	if r == nil || !r.available do return false
	chrome_renderer_set_viewport(r, width, height)
	return surface.chrome_surface_resize(&r.surface, r.device, r.width, r.height, r.format)
}

chrome_renderer_mark_dirty :: proc(r: ^Chrome_Renderer, dirty: bool = true) {
	if r != nil {
		surface.chrome_surface_mark_dirty(&r.surface, dirty)
	}
}

chrome_renderer_is_dirty :: proc(r: ^Chrome_Renderer) -> bool {
	if r == nil do return false
	return surface.chrome_surface_is_dirty(&r.surface)
}

// chrome_renderer_needs_redraw hashes dl with the renderer's viewport dimensions
// using draw_list.ui_draw_list_hash. If the hash changed (or no hash is cached yet),
// it updates last_dl_hash, marks the surface dirty, and returns true.
// Otherwise it returns whether the surface is already dirty.
chrome_renderer_needs_redraw :: proc(r: ^Chrome_Renderer, dl: ^draw_list.Ui_Draw_List) -> bool {
	if r == nil || !r.available || dl == nil do return false
	dl_hash := draw_list.ui_draw_list_hash(dl, f32(r.width), f32(r.height))
	if !r.has_dl_hash || dl_hash != r.last_dl_hash {
		r.last_dl_hash = dl_hash
		r.has_dl_hash = true
		surface.chrome_surface_mark_dirty(&r.surface, true)
		return true
	}
	return surface.chrome_surface_is_dirty(&r.surface)
}
