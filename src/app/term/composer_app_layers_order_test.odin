package term

import "core:testing"

import composer "../../../packages/composer"
import mux_feat "../../features/multiplexer"

@test
test_app_layer_order_matches_fi2_for_tiled_and_z_sorted_floating :: proc(t: ^testing.T) {
	cv: Composer_View
	_test_view(&cv)
	s := _new_session(1, true, 7)
	defer _free_session(s)

	mux: mux_feat.Multiplexer
	mux_feat.multiplexer_init(&mux, {})
	defer delete(mux.panes)
	p1 := mux_feat.multiplexer_add_terminal_pane(&mux, s, 0)
	p2 := mux_feat.multiplexer_add_terminal_pane(&mux, s, 1)
	lo := mux_feat.multiplexer_add_terminal_pane(&mux, s, 2)
	hi := mux_feat.multiplexer_add_terminal_pane(&mux, s, 3)
	lo2 := mux_feat.multiplexer_add_terminal_pane(&mux, s, 4)
	mux_feat.multiplexer_get_pane(&mux, lo).z = 5
	mux_feat.multiplexer_get_pane(&mux, hi).z = 10
	mux_feat.multiplexer_get_pane(&mux, lo2).z = 5
	for id in ([3]u32{lo, hi, lo2}) {
		p := mux_feat.multiplexer_get_pane(&mux, id)
		p.is_floating, p.rect = true, {0, 0, 100, 100}
	}

	// Deliberately unsorted input: tiled order is pane order, floating is z then pane id.
	wants := [5]App_Layer_Want{
		{key = {rawptr(s), 2}, pane_id = lo, pane_order = 2, z = 5, floating = true, layer_id = 302},
		{key = {rawptr(s), 1}, pane_id = p2, pane_order = 1, layer_id = 301},
		{key = {rawptr(s), 4}, pane_id = lo2, pane_order = 4, z = 5, floating = true, layer_id = 304},
		{key = {rawptr(s), 0}, pane_id = p1, pane_order = 0, layer_id = 300},
		{key = {rawptr(s), 3}, pane_id = hi, pane_order = 3, z = 10, floating = true, layer_id = 303},
	}
	// Unfocused / tiled focus: cursor stays below CHROME so pills and bars cover it.
	order: [COMPOSER_LAYER_ORDER_CAP]composer.Layer_Id
	count := composer_view_build_layer_order(&cv, &mux, wants[:], order[:])
	expect_tiled := [9]composer.Layer_Id{TERMINAL_LAYER_ID, 300, 301, CURSOR_LAYER_ID, CHROME_LAYER_ID, POPUP_LAYER_ID, 302, 304, 303}
	testing.expect_value(t, count, len(expect_tiled))
	for i in 0 ..< min(count, len(expect_tiled)) do testing.expect_value(t, order[i], expect_tiled[i])

	// Focused floating popup: cursor renders above the popup's layers.
	mux.focused_pane_id = hi
	count = composer_view_build_layer_order(&cv, &mux, wants[:], order[:])
	expect_float := [9]composer.Layer_Id{TERMINAL_LAYER_ID, 300, 301, CHROME_LAYER_ID, POPUP_LAYER_ID, 302, 304, 303, CURSOR_LAYER_ID}
	testing.expect_value(t, count, len(expect_float))
	for i in 0 ..< min(count, len(expect_float)) do testing.expect_value(t, order[i], expect_float[i])

	// The Overview covers everything else.
	count = composer_view_build_layer_order(&cv, &mux, wants[:], order[:], chrome_on_top = true)
	on_top := [9]composer.Layer_Id{TERMINAL_LAYER_ID, 300, 301, POPUP_LAYER_ID, 302, 304, 303, CURSOR_LAYER_ID, CHROME_LAYER_ID}
	testing.expect_value(t, count, len(on_top))
	for i in 0 ..< min(count, len(on_top)) do testing.expect_value(t, order[i], on_top[i])
}

@test
test_hit_test_and_composer_order_share_the_top_floating_pane :: proc(t: ^testing.T) {
	cv: Composer_View
	_test_view(&cv)
	s := _new_session(1, true, 7)
	defer _free_session(s)

	mux: mux_feat.Multiplexer
	mux_feat.multiplexer_init(&mux, {})
	defer delete(mux.panes)
	lo := mux_feat.multiplexer_add_terminal_pane(&mux, s, 2)
	hi := mux_feat.multiplexer_add_terminal_pane(&mux, s, 3)
	same := mux_feat.multiplexer_add_terminal_pane(&mux, s, 4)
	mux_feat.multiplexer_get_pane(&mux, lo).z = 5
	mux_feat.multiplexer_get_pane(&mux, hi).z = 10
	mux_feat.multiplexer_get_pane(&mux, same).z = 5
	for id in ([3]u32{lo, hi, same}) {
		p := mux_feat.multiplexer_get_pane(&mux, id)
		p.is_floating, p.rect = true, {100, 100, 200, 200}
	}

	top := mux_feat.multiplexer_pane_at(&mux, 150, 120)
	testing.expect(t, top != nil && top.id == hi, "hit test must pick the highest z popup")
	ordered: [mux_feat.MAX_FLOATING_ORDER]^mux_feat.Pane_Entry
	n := mux_feat.multiplexer_floating_pane_order(&mux, ordered[:])
	testing.expect_value(t, n, 3)
	testing.expect_value(t, ordered[n-1].id, hi)

	wants := [3]App_Layer_Want{
		{key = {rawptr(s), 2}, floating = true, z = 5, layer_id = 302},
		{key = {rawptr(s), 3}, floating = true, z = 10, layer_id = 303},
		{key = {rawptr(s), 4}, floating = true, z = 5, layer_id = 304},
	}
	mux.focused_pane_id = hi
	order: [COMPOSER_LAYER_ORDER_CAP]composer.Layer_Id
	count := composer_view_build_layer_order(&cv, &mux, wants[:], order[:])
	testing.expect_value(t, count, 7)
	testing.expect_value(t, order[count-2], 303)
}
