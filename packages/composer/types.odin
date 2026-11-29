package composer

// Package composer defines the core layer data types and geometry primitives
// for the OS-Style Layer Compositor Architecture.
// Part of core_composer: Tier 1 Autonomous Core Primitives.
//
// Invariants:
// 1. ZERO Horizontal Dependencies: Imports ONLY base:runtime and contract "../../src/core/render/contract".
//    No imports of terminal, chrome, ui, platform, or app.
// 2. Zero dynamic heap allocation during steady-state.
// 3. Strict adherence to Odin -strict-style.

import "base:runtime"
import contract "../../src/core/render/contract"

COMPOSER_LAYER_BUCKET :: u32(256)
COMPOSER_APP_LAYERS   :: 8
COMPOSER_APP_VRAM     :: u64(128) * 1024 * 1024

// composer_quantize_layer_cap rounds target up to the next COMPOSER_LAYER_BUCKET
// multiple and never shrinks below prev_cap, avoiding GPU texture churn on resize.
composer_quantize_layer_cap :: proc "contextless" (prev_cap, target: u32) -> u32 {
	t := max(u32(1), target)
	rounded := ((t + COMPOSER_LAYER_BUCKET - 1) / COMPOSER_LAYER_BUCKET) * COMPOSER_LAYER_BUCKET
	return max(prev_cap, rounded)
}

Composer_Rect :: struct {
	x, y, w, h: f32,
}

Layer_Id :: distinct u32

CHROME_LAYER_ID: Layer_Id : 0xFFFF_FFFE
MODAL_LAYER_ID:  Layer_Id : 0xFFFF_FFFF

Layer_Kind :: enum int {
	Terminal,
	Chrome,
	Overlay,
	Pixel_Buffer,
}

Composer_Layer :: struct {
	id:            Layer_Id,
	slot_index:    int,
	kind:          Layer_Kind,
	format:        contract.Gpu_Format,
	texture:       contract.Gpu_Texture,
	view:          contract.Gpu_TextureView,
	depth_texture: contract.Gpu_Texture,
	depth_view:    contract.Gpu_TextureView,
	has_depth:     bool,
	width:         u32,
	height:        u32,
	cap_width:     u32,
	cap_height:    u32,
	dest_rect:     Composer_Rect,
	scissor_rect:  Composer_Rect,
	is_dirty:      bool,
	opacity:       f32,
	corner_radius: f32,
	last_frame:    u64,
	version:       u32,
	in_use:        bool,
}

rect_make :: proc(x, y, w, h: f32) -> Composer_Rect {
	return Composer_Rect{x = x, y = y, w = w, h = h}
}

rect_contains :: proc(r: Composer_Rect, px, py: f32) -> bool {
	return px >= r.x && px < (r.x + r.w) &&
	       py >= r.y && py < (r.y + r.h)
}
