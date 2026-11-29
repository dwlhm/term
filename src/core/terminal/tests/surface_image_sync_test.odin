package terminal_tests

// S2a: OSC 8400 surface image bindings carried through state sync frames.

import "core:testing"
import term "../"
import ext "../extension"
import ss "../../../../packages/state_sync"
import build "../../../../packages/state_sync/build"
import cells "../../../../packages/state_sync/cells"

@(private = "file")
_Rig :: struct {
	core:   term.Terminal,
	view:   term.Terminal,
	sync:   ss.Attach_Sync,
	cm:     cells.Cell_Mirror,
}

@(private = "file")
_rig_init :: proc(t: ^testing.T, r: ^_Rig, rows, cols: int) {
	term.terminal_init(&r.core, rows, cols)
	term.terminal_init(&r.view, rows, cols)
	term.terminal_register_extension(&r.core, ext.kitty_graphics_extension_make())
	term.terminal_register_extension(&r.view, ext.kitty_graphics_extension_make())
	caps := ss.Caps{.State_Sync, .Semantic_Input, .Images, .Surfaces, .History}
	budget := ss.History_Budget{0, ss.DEFAULT_HISTORY_MAX}
	testing.expect_value(t, ss.sync_init(&r.sync, caps, budget), ss.Error.None)
	cells.cells_init(&r.cm, &r.view)
}

@(private = "file")
_rig_destroy :: proc(r: ^_Rig) {
	cells.cells_destroy(&r.cm)
	ss.sync_destroy(&r.sync)
	term.terminal_destroy(&r.view)
	term.terminal_destroy(&r.core)
}

@(private = "file")
_step :: proc(t: ^testing.T, r: ^_Rig) -> (f: ss.Frame, ok: bool) {
	err := build.frame_build(&r.core, &r.sync, &f, context.temp_allocator)
	if !testing.expect_value(t, err, ss.Error.None) do return f, false
	if !testing.expect_value(t, cells.cells_apply(&r.cm, &f), ss.Error.None) do return f, false
	if !testing.expect_value(t, ss.sync_ack(&r.sync, f.seq), ss.Error.None) do return f, false
	return f, true
}

@(private = "file")
_grid_change_of :: proc(f: ss.Frame, id: ss.Grid_Id) -> (gc: ss.Grid_Change, ok: bool) {
	for g in f.grids do if g.desc.id == id do return g, true
	return {}, false
}

// Builder & mirror: surface without bind -> image 0; bind -> Grid Update with
// image/fit; unbind -> Update image 0; viewer mirrors exact image_id and fit.
@(test)
test_s2a_surface_image_bind_and_mirror :: proc(t: ^testing.T) {
	r: _Rig
	_rig_init(t, &r, 12, 40)
	defer _rig_destroy(&r)

	// 1. Create popup surface 5
	term.terminal_feed_string(&r.core, "\x1b]8400;3;5;12;4;0;0;0;5;1;0\x1b\\")
	f1, ok1 := _step(t, &r)
	if !testing.expect(t, ok1, "popup created and synced") do return
	gc1, found1 := _grid_change_of(f1, 5)
	if !testing.expect(t, found1 && gc1.op == .Create, "Grid_Change Create") do return
	testing.expect_value(t, gc1.desc.image, u32(0))
	testing.expect_value(t, gc1.desc.fit, u8(0))
	vs := term.terminal_surface_find(&r.view, 5)
	if !testing.expect(t, vs != nil, "viewer has surface 5") do return
	testing.expect_value(t, vs.image_id, u32(0))

	// 2. Bind Kitty image 7 with fit Cover (1)
	term.terminal_feed_string(&r.core, "\x1b]8400;10;5;7;1\x1b\\")
	f2, ok2 := _step(t, &r)
	if !testing.expect(t, ok2, "bind pumped and synced") do return
	gc2, found2 := _grid_change_of(f2, 5)
	if !testing.expect(t, found2 && gc2.op == .Update, "Grid_Change Update on bind") do return
	testing.expect_value(t, gc2.desc.image, u32(7))
	testing.expect_value(t, gc2.desc.fit, u8(1))
	cs := term.terminal_surface_find(&r.core, 5)
	vs = term.terminal_surface_find(&r.view, 5)
	testing.expect_value(t, vs.image_id, cs.image_id)
	testing.expect_value(t, vs.fit, cs.fit)

	// 3. Unbind image (bind 0)
	term.terminal_feed_string(&r.core, "\x1b]8400;10;5;0\x1b\\")
	f3, ok3 := _step(t, &r)
	if !testing.expect(t, ok3, "unbind pumped and synced") do return
	gc3, found3 := _grid_change_of(f3, 5)
	if !testing.expect(t, found3 && gc3.op == .Update, "Grid_Change Update on unbind") do return
	testing.expect_value(t, gc3.desc.image, u32(0))
	vs = term.terminal_surface_find(&r.view, 5)
	testing.expect_value(t, vs.image_id, u32(0))
}

// EC-4: Bind to an image id before its frame is transmitted -> Grid_Desc
// carries id, no Image_Define; then frame arrives -> Image_Define arrives and
// desc stays.
@(test)
test_s2a_bind_before_transmission_ec4 :: proc(t: ^testing.T) {
	r: _Rig
	_rig_init(t, &r, 12, 40)
	defer _rig_destroy(&r)

	// Create surface 5 and bind image 99 before any image frame is sent
	term.terminal_feed_string(&r.core, "\x1b]8400;3;5;12;4;0;0;0;5;1;0\x1b\\\x1b]8400;10;5;99;2\x1b\\")
	f1, ok1 := _step(t, &r)
	if !testing.expect(t, ok1, "bind without frame pumped") do return
	gc1, found1 := _grid_change_of(f1, 5)
	if !testing.expect(t, found1, "Grid_Change found") do return
	testing.expect_value(t, gc1.desc.image, u32(99))
	testing.expect_value(t, gc1.desc.fit, u8(2))
	testing.expect_value(t, len(f1.images), 0) // No Image_Define yet

	// Now transmit image 99
	term.terminal_feed_string(&r.core, "\x1b_Ga=t,q=2,i=99,f=32,s=1,v=1;AAAAAA==\x1b\\")
	f2, ok2 := _step(t, &r)
	if !testing.expect(t, ok2, "frame arrival pumped") do return
	if !testing.expect(t, len(f2.images) == 1 && f2.images[0].id == 99, "Image_Define arrives") do return
	cs := term.terminal_surface_find(&r.core, 5)
	vs := term.terminal_surface_find(&r.view, 5)
	testing.expect_value(t, vs.image_id, cs.image_id)
	testing.expect_value(t, vs.fit, cs.fit)
}
