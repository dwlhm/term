package term

// Multi-Layer WGPU Composition Presentation Pass
// Part of Tier 3 Application Shell (src/app/term/*).

import contract "../../../packages/composer/backend"
import snapshot "../../core/render/snapshot"
import composer "../../../packages/composer"
import pipeline "../../../packages/composer/pipeline"
import scheduler "../../../packages/composer/scheduler"

TERMINAL_LAYER_ID: composer.Layer_Id : 101
POPUP_LAYER_ID:    composer.Layer_Id : 125
CURSOR_LAYER_ID:   composer.Layer_Id : 151
CHROME_LAYER_ID:   composer.Layer_Id : 201

COMPOSER_LAYER_BUCKET :: u32(256)

@(private)
_quantize_layer_cap :: proc(prev_cap, target: u32) -> u32 {
	t := max(u32(1), target)
	rounded := ((t + COMPOSER_LAYER_BUCKET - 1) / COMPOSER_LAYER_BUCKET) * COMPOSER_LAYER_BUCKET
	return max(prev_cap, rounded)
}

Composer_View :: struct {
	pipe:     pipeline.Composer_Pipeline,
	sched:    scheduler.Frame_Scheduler,
	device:   contract.Gpu_Device,
	queue:    contract.Gpu_Queue,
	format:   contract.Gpu_Format,
	screen_w: f32,
	screen_h: f32,
	app_keys:  [composer.COMPOSER_APP_LAYERS]App_Layer_Key,
	app_pixels: [composer.COMPOSER_APP_LAYERS]App_Pixel_Slot,
	snapshots: snapshot.Snapshot_Store, // keyed by Tab_Entry.id
	drawn_tab: Drawn_Tab,
	capture_drawn: bool, // the next drawing of the terminal layer also takes the active tab's picture
}

@(private)
_acquire_full_layer :: proc(cv: ^Composer_View, id: composer.Layer_Id, kind: composer.Layer_Kind, w, h: u32) {
	l, ok := pipeline.composer_pipeline_acquire_layer(&cv.pipe, id, kind, w, h)
	if ok && l != nil {
		l.dest_rect = composer.rect_make(0, 0, f32(l.width), f32(l.height))
		l.scissor_rect = composer.rect_make(0, 0, cv.screen_w, cv.screen_h)
		l.opacity = 1.0
	}
	pipeline.composer_pipeline_mark_dirty(&cv.pipe, id)
	scheduler.scheduler_mark_damage(&cv.sched, id)
}

composer_view_init :: proc(
	cv: ^Composer_View,
	device: contract.Gpu_Device,
	queue: contract.Gpu_Queue,
	format: contract.Gpu_Format,
	screen_w, screen_h: f32,
) -> bool {
	if cv == nil do return false
	cv.device, cv.queue, cv.format = device, queue, format
	cv.screen_w, cv.screen_h = screen_w, screen_h
	cv.app_keys = {}
	cv.app_pixels = {}

	cv.drawn_tab = {}

	if !pipeline.composer_pipeline_init(&cv.pipe, device, queue, format, screen_w, screen_h) do return false
	if !snapshot.snapshot_store_init(&cv.snapshots, device, queue, format) do return false
	scheduler.scheduler_init(&cv.sched)

	w := _quantize_layer_cap(0, u32(screen_w))
	h := _quantize_layer_cap(0, u32(screen_h))
	_acquire_full_layer(cv, TERMINAL_LAYER_ID, .Terminal, w, h)
	_acquire_full_layer(cv, CHROME_LAYER_ID, .Chrome, w, h)

	lcur, ok_cur := pipeline.composer_pipeline_acquire_layer(&cv.pipe, CURSOR_LAYER_ID, .Overlay, 16, 16)
	if ok_cur && lcur != nil {
		lcur.dest_rect = composer.rect_make(0, 0, 0, 0)
		lcur.scissor_rect = lcur.dest_rect
		lcur.opacity = 0.0
	}
	pipeline.composer_pipeline_mark_dirty(&cv.pipe, CURSOR_LAYER_ID)
	scheduler.scheduler_mark_damage(&cv.sched, CURSOR_LAYER_ID)

	order: [COMPOSER_LAYER_ORDER_CAP]composer.Layer_Id
	composer_view_build_layer_order(cv, nil, nil, order[:])
	return true
}

composer_view_destroy :: proc(cv: ^Composer_View) {
	if cv == nil do return
	snapshot.snapshot_store_destroy(&cv.snapshots)
	pipeline.composer_pipeline_destroy(&cv.pipe)
	cv.app_keys = {}
	cv.app_pixels = {}
	cv.drawn_tab = {}
}

// composer_view_set_clear_color takes a straight-alpha color. The window's surface holds
// premultiplied pixels (the blend state writes src.rgb * src.a), so the clear must match.
composer_view_set_clear_color :: proc(cv: ^Composer_View, color: [4]f64) {
	if cv == nil do return
	a := color[3]
	pipeline.composer_pipeline_set_clear_color(&cv.pipe, {color[0] * a, color[1] * a, color[2] * a, a})
}

composer_view_resize :: proc(cv: ^Composer_View, screen_w, screen_h: f32) {
	if cv == nil do return
	cv.screen_w = screen_w
	cv.screen_h = screen_h
	pipeline.composer_pipeline_resize(&cv.pipe, screen_w, screen_h)

	cur_lt := pipeline.composer_pipeline_get_layer(&cv.pipe, TERMINAL_LAYER_ID)
	cur_lp := pipeline.composer_pipeline_get_layer(&cv.pipe, POPUP_LAYER_ID)
	cur_lc := pipeline.composer_pipeline_get_layer(&cv.pipe, CHROME_LAYER_ID)

	tw := _quantize_layer_cap(cur_lt.width if cur_lt != nil else 0, u32(screen_w))
	th := _quantize_layer_cap(cur_lt.height if cur_lt != nil else 0, u32(screen_h))
	pw := _quantize_layer_cap(cur_lp.width if cur_lp != nil else 0, u32(screen_w))
	ph := _quantize_layer_cap(cur_lp.height if cur_lp != nil else 0, u32(screen_h))
	cw := _quantize_layer_cap(cur_lc.width if cur_lc != nil else 0, u32(screen_w))
	ch := _quantize_layer_cap(cur_lc.height if cur_lc != nil else 0, u32(screen_h))

	_acquire_full_layer(cv, TERMINAL_LAYER_ID, .Terminal, tw, th)
	if cur_lp != nil {
		_acquire_full_layer(cv, POPUP_LAYER_ID, .Terminal, pw, ph)
	}
	_acquire_full_layer(cv, CHROME_LAYER_ID, .Chrome, cw, ch)
}

composer_view_sync_popup :: proc(cv: ^Composer_View, want: bool) {
	if cv == nil do return
	popup := pipeline.composer_pipeline_get_layer(&cv.pipe, POPUP_LAYER_ID)
	if want {
		if popup != nil do return
		w := _quantize_layer_cap(0, u32(cv.screen_w))
		h := _quantize_layer_cap(0, u32(cv.screen_h))
		_acquire_full_layer(cv, POPUP_LAYER_ID, .Terminal, w, h)
	} else if popup != nil {
		pipeline.composer_pipeline_release_layer(&cv.pipe, POPUP_LAYER_ID)
	}
}

composer_view_get_layers :: proc(
	cv: ^Composer_View,
) -> (term_layer: ^composer.Composer_Layer, chrome_layer: ^composer.Composer_Layer) {
	if cv == nil do return nil, nil
	term_layer = pipeline.composer_pipeline_get_layer(&cv.pipe, TERMINAL_LAYER_ID)
	chrome_layer = pipeline.composer_pipeline_get_layer(&cv.pipe, CHROME_LAYER_ID)
	return term_layer, chrome_layer
}
