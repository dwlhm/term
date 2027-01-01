package term

// App-owned composer layers: per-frame wants, stable ids, quota fallback and
// one layer order shared with pane hit-testing and rendering.

import composer "../../../packages/composer"
import layer "../../../packages/composer/layer"
import pipeline "../../../packages/composer/pipeline"
import scheduler "../../../packages/composer/scheduler"
import chrome_splits "../../../packages/splits"
import core_terminal "../../../packages/vt"
import mux_feat "../../features/multiplexer"

// App ids live at 300..307; system ids are 101, 125, 151 and 201.
APP_LAYER_ID_FIRST :: 300
APP_LAYER_ID_LAST  :: APP_LAYER_ID_FIRST + composer.COMPOSER_APP_LAYERS - 1
MAX_APP_LAYER_WANTS :: 32
COMPOSER_LAYER_ORDER_CAP :: layer.MAX_COMPOSER_LAYERS

App_Layer_Key :: struct {
	session:    rawptr,
	surface_id: u16,
}

App_Layer_Want :: struct {
	key:        App_Layer_Key,
	pane_id:    u32,
	rect:       [4]f32,
	z:          int,
	floating:   bool,
	pane_order: int,
	layer_id:   composer.Layer_Id,
	fallback:   bool,
}

_same_key :: proc(a, b: App_Layer_Key) -> bool {
	return a.session == b.session && a.surface_id == b.surface_id
}

@(private = "file")
_in_active_tab :: proc(panes: []mux_feat.Pane_Entry, p: ^mux_feat.Pane_Entry, tree: ^chrome_splits.Split_Node) -> bool {
	if tree == nil || p == nil do return false
	if !p.is_floating do return chrome_splits.split_tree_find_leaf(tree, p.id) != nil
	for i in 0 ..< len(panes) {
		root := &panes[i]
		in_tree := chrome_splits.split_tree_find_leaf(tree, root.id) != nil
		if root.session == p.session && root.surface_id == 0 && in_tree do return true
	}
	return false
}

// composer_view_build_app_layer_wants is pure: only the active tab's visible,
// image-bound surface panes with a padded rect above 1 px contribute a want.
composer_view_build_app_layer_wants :: proc(
	panes: []mux_feat.Pane_Entry,
	active_tree: ^chrome_splits.Split_Node,
	out: []App_Layer_Want,
) -> int {
	n := 0
	for i in 0 ..< len(panes) {
		p := &panes[i]
		if p.kind != .Terminal || p.session == nil || p.surface_id == 0 do continue
		if p.rect[2] <= 1 || p.rect[3] <= 1 do continue
		if !_in_active_tab(panes, p, active_tree) do continue
		s := core_terminal.terminal_surface_find(&p.session.term, p.surface_id)
		if s == nil || !s.visible || s.image_id == 0 do continue
		if n >= len(out) do break
		out[n] = App_Layer_Want{
			key      = App_Layer_Key{rawptr(p.session), p.surface_id},
			pane_id  = p.id,
			rect     = p.rect,
			z        = p.z,
			floating = p.is_floating,
			pane_order = i,
		}
		n += 1
	}
	return n
}

// app_layer_wants_drop_floating drops the floating wants, or only those that touch under, a rect
// in the wants' pixels. It keeps the others in order and returns how many.
app_layer_wants_drop_floating :: proc(wants: []App_Layer_Want, under: Maybe([4]f32) = nil) -> int {
	n := 0
	for w in wants {
		if w.floating {
			r, only_touching := under.?
			if !only_touching do continue
			a := w.rect
			if a[0] < r[0] + r[2] && a[0] + a[2] > r[0] && a[1] < r[1] + r[3] && a[1] + a[3] > r[1] do continue
		}
		wants[n] = w
		n += 1
	}
	return n
}

@(private = "file")
_want_area ::proc(w: App_Layer_Want) -> f32 {
	return max(0.0, w.rect[2]) * max(0.0, w.rect[3])
}

@(private = "file")
_want_before :: proc(a, b: App_Layer_Want) -> bool {
	if a.z != b.z do return a.z > b.z
	area_a, area_b := _want_area(a), _want_area(b)
	if area_a != area_b do return area_a > area_b
	return a.pane_order < b.pane_order
}

@(private = "file")
_sort_wants :: proc(wants: []App_Layer_Want, out: []int) -> int {
	n := min(len(wants), len(out))
	for i in 0 ..< n do out[i] = i
	for i in 1 ..< n {
		k := i
		for k > 0 && _want_before(wants[i], wants[out[k-1]]) {
			out[k] = out[k-1]
			k -= 1
		}
		out[k] = i
	}
	return n
}

@(private = "file")
_slot_of :: proc(slots: []App_Layer_Key, key: App_Layer_Key) -> int {
	for i in 0 ..< len(slots) {
		if _same_key(slots[i], key) do return i
	}
	return -1
}

@(private = "file")
_assign_slots :: proc(cv: ^Composer_View, wants: []App_Layer_Want, order: []int) -> [composer.COMPOSER_APP_LAYERS]App_Layer_Key {
	slots: [composer.COMPOSER_APP_LAYERS]App_Layer_Key
	for i in order {
		key := wants[i].key
		if s := _slot_of(cv.app_keys[:], key); s >= 0 do slots[s] = key
	}
	for i in order {
		key := wants[i].key
		if _slot_of(slots[:], key) >= 0 do continue
		for s in 0 ..< len(slots) {
			if !_same_key(slots[s], {}) do continue
			slots[s] = key
			break
		}
	}
	return slots
}

@(private = "file")
_release_unwanted :: proc(cv: ^Composer_View, slots: []App_Layer_Key) {
	for s in 0 ..< len(cv.app_keys) {
		old := cv.app_keys[s]
		if _same_key(old, {}) do continue
		if _slot_of(slots, old) >= 0 do continue
		layer.layer_pool_release(&cv.pipe.layer_pool, composer.Layer_Id(APP_LAYER_ID_FIRST + u32(s)))
		cv.app_keys[s] = {}
		cv.app_pixels[s] = {}
	}
}

// composer_view_sync_app_layers keeps the eight highest-z/largest wants on app
// layers and uploads a bound image only when its version or texture changed.
composer_view_sync_app_layers :: proc(cv: ^Composer_View, wants: []App_Layer_Want, visible: bool = true, popup_opacity: f32 = 1.0) {
	if cv == nil do return
	for i in 0 ..< len(wants) {
		wants[i].layer_id = 0
		wants[i].fallback = true
	}
	_clear_fallbacks(wants)
	order: [MAX_APP_LAYER_WANTS]int
	count := _sort_wants(wants, order[:])
	slots := _assign_slots(cv, wants, order[:count])
	_release_unwanted(cv, slots[:])
	for k in order[:count] {
		w := &wants[k]
		slot := _slot_of(slots[:], w.key)
		if slot < 0 do continue
		id := composer.Layer_Id(APP_LAYER_ID_FIRST + u32(slot))
		width, height := u32(w.rect[2]), u32(w.rect[3])
		if !layer.layer_pool_app_room(&cv.pipe.layer_pool, width, height, .RGBA8_Unorm) {
			cv.app_keys[slot] = {}
			cv.app_pixels[slot] = {}
			continue
		}
		l, ok := layer.layer_pool_acquire(&cv.pipe.layer_pool, cv.pipe.device, id, .Pixel_Buffer, width, height, .RGBA8_Unorm)
		if !ok || l == nil {
			cv.app_keys[slot] = {}
			cv.app_pixels[slot] = {}
			continue
		}
		l.scissor_rect = composer.rect_make(0, 0, cv.screen_w, cv.screen_h)
		want_op: f32 = clamp(popup_opacity, f32(0.0), f32(1.0)) if w.floating else f32(1.0)
		opacity_changed := l.opacity != want_op
		l.opacity = want_op
		changed := app_pixels_sync_slot(cv, &cv.app_pixels[slot], l, w, visible)
		if changed {
			pipeline.composer_pipeline_mark_dirty(&cv.pipe, id)
			scheduler.scheduler_mark_damage(&cv.sched, id)
		} else if opacity_changed {
			scheduler.scheduler_mark_damage(&cv.sched, id)
		}
		cv.app_keys[slot] = w.key
		w.layer_id, w.fallback = id, false
	}
	_mark_fallback_wants(wants)
}

@(private = "file")
_tiled_layer_indices :: proc(wants: []App_Layer_Want, out: []int) -> int {
	n := 0
	for i in 0 ..< min(len(wants), len(out)) {
		w := wants[i]
		if w.fallback || w.floating || w.layer_id == 0 do continue
		out[n] = i
		n += 1
	}
	for i in 1 ..< n {
		idx := out[i]
		k := i
		for k > 0 && wants[idx].pane_order < wants[out[k-1]].pane_order {
			out[k] = out[k-1]
			k -= 1
		}
		out[k] = idx
	}
	return n
}

@(private = "file")
_order_put :: proc(order: []composer.Layer_Id, n: ^int, id: composer.Layer_Id) {
	if n^ < len(order) do order[n^] = id
	n^ += 1
}

// composer_view_build_layer_order is the single order builder for init, resize,
// popup changes and per-frame app layers:
//   - Focused tiled pane (or none): TERMINAL, tiled app, CURSOR, CHROME, POPUP, floating app.
//   - Focused floating pane: TERMINAL, tiled app, CHROME, POPUP, floating app, CURSOR.
// chrome_on_top puts CHROME last: the Overview covers the popups too, except while a peek's
// terminal is in front of it (peek.odin).
composer_view_build_layer_order :: proc(
	cv: ^Composer_View,
	mux: ^mux_feat.Multiplexer,
	wants: []App_Layer_Want,
	order: []composer.Layer_Id,
	chrome_on_top := false,
) -> int {
	if cv == nil do return 0
	focused := mux_feat.multiplexer_get_focused_pane(mux) if mux != nil else nil
	cursor_floating := focused != nil && focused.is_floating
	n := 0
	_order_put(order, &n, TERMINAL_LAYER_ID)
	tiled: [MAX_APP_LAYER_WANTS]int
	nt := _tiled_layer_indices(wants, tiled[:])
	for i in 0 ..< nt do _order_put(order, &n, wants[tiled[i]].layer_id)
	if !cursor_floating do _order_put(order, &n, CURSOR_LAYER_ID)
	if !chrome_on_top do _order_put(order, &n, CHROME_LAYER_ID)
	_order_put(order, &n, POPUP_LAYER_ID)
	panes: [mux_feat.MAX_FLOATING_ORDER]^mux_feat.Pane_Entry
	count := mux_feat.multiplexer_floating_pane_order(mux, panes[:])
	for i in 0 ..< count {
		p := panes[i]
		key := App_Layer_Key{rawptr(p.session), p.surface_id}
		for w in wants {
			if w.fallback || !w.floating || w.layer_id == 0 || !_same_key(w.key, key) do continue
			_order_put(order, &n, w.layer_id)
			break
		}
	}
	if cursor_floating do _order_put(order, &n, CURSOR_LAYER_ID)
	if chrome_on_top do _order_put(order, &n, CHROME_LAYER_ID)
	pipeline.composer_pipeline_set_layer_order(&cv.pipe, order[:min(n, len(order))])
	return n
}
