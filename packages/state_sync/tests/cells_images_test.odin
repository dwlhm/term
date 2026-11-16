package state_sync_tests

// S6c: a viewer's images (state_sync/cells/images.odin). A define waits for
// its pixels, then the viewer's kitty extension shows it at the core's
// placement; scrolling re-seats it without the core; deleting releases it.

import "core:slice"
import "core:testing"
import ss ".."
import cells "../cells"
import terminal "../../../src/core/terminal"
import extension "../../../src/core/terminal/extension"

@(private = "file")
_Viewer :: struct {
	term: terminal.Terminal,
	cm:   cells.Cell_Mirror,
}

@(private = "file")
_open :: proc(t: ^testing.T) -> (r: ^Rig, v: ^_Viewer) {
	r = rig_open(t, 6, 20)
	terminal.terminal_register_extension(&r.term, extension.kitty_graphics_extension_make())
	v = new(_Viewer)
	terminal.terminal_init(&v.term, 6, 20)
	terminal.terminal_register_extension(&v.term, extension.kitty_graphics_extension_make())
	cells.cells_init(&v.cm, &v.term)
	return
}

@(private = "file")
_close :: proc(r: ^Rig, v: ^_Viewer) {
	cells.cells_destroy(&v.cm)
	terminal.terminal_destroy(&v.term)
	free(v)
	rig_close(r)
}

// _sync applies the core's next frame to the viewer; pixels: hand it every
// frame's pixels as a local client would get them.
@(private = "file")
_sync :: proc(t: ^testing.T, r: ^Rig, v: ^_Viewer, pixels: bool) -> bool {
	f, ok := rig_frame(t, r)
	if !ok do return false
	if !testing.expect_value(t, cells.cells_apply(&v.cm, &f), ss.Error.None) do return false
	if pixels do for d in f.images do for fr in d.frames {
		testing.expect(t, cells.cells_add_pixels(&v.cm, fr.hash, {bytes = slice.clone(fr.rgba)}), "wanted pixels are kept")
	}
	return testing.expect_value(t, ss.sync_ack(&r.sync, f.seq), ss.Error.None)
}

@(private = "file")
_image :: proc(t: ^terminal.Terminal, id: u32) -> ^extension.Kitty_Image {
	for &img in terminal.terminal_kitty_state(t).images do if img.id == id do return &img
	return nil
}

@(private = "file")
_rows_of :: proc(t: ^terminal.Terminal) -> (rows: [dynamic]int) {
	rows = make([dynamic]int, context.temp_allocator)
	for p in terminal.terminal_kitty_state(t).placements do if p.is_active do append(&rows, p.y_row)
	return
}

@(test)
test_s6c_viewer_shows_images_once_it_holds_their_pixels :: proc(t: ^testing.T) {
	r, v := _open(t)
	defer _close(r, v)
	rig_feed(r, "\x1b[3;2H\x1b_Ga=T,i=1,f=32,s=2,v=1,c=2,r=1,q=2;/wAA/wD/AP8=\x1b\\")
	if !_sync(t, r, v, false) do return
	wanted := make([dynamic]u64, context.temp_allocator)
	cells.cells_pixels_wanted(&v.cm, &wanted)
	if !testing.expectf(t, len(wanted) == 1 && _image(&v.term, 1) == nil, "before its pixels: %d wanted, image shown %v", len(wanted), _image(&v.term, 1) != nil) do return
	testing.expect(t, !cells.cells_add_pixels(&v.cm, 12345, {bytes = make([]u8, 8)}), "pixels nobody asked for are refused")
	testing.expect(t, !cells.cells_add_pixels(&v.cm, wanted[0], {bytes = make([]u8, 4)}), "pixels of the wrong size are refused")
	core_px := _image(&r.term, 1).pixels
	if !testing.expect(t, cells.cells_add_pixels(&v.cm, wanted[0], {bytes = slice.clone(core_px)}), "the pixels are kept") do return
	img := _image(&v.term, 1)
	if !testing.expect(t, img != nil && img.borrowed && img.is_active && slice.equal(img.pixels, core_px), "the viewer shows the core's pixels") do return
	testing.expect_value(t, len(_rows_of(&v.term)), 1)
	testing.expect(t, slice.equal(_rows_of(&v.term)[:], _rows_of(&r.term)[:]), "placed on the core's row")
	// output scrolls the screen: the viewer re-seats the placement itself
	rig_feed(r, "\x1b[6;1H\r\n\r\n")
	if !_sync(t, r, v, false) do return
	testing.expectf(t, slice.equal(_rows_of(&v.term)[:], _rows_of(&r.term)[:]), "after a scroll: viewer %v, core %v", _rows_of(&v.term), _rows_of(&r.term))
	// deleting the image removes it and its placement
	rig_feed(r, "\x1b_Ga=d,d=I,i=1,q=2\x1b\\")
	if !_sync(t, r, v, false) do return
	testing.expect(t, _image(&v.term, 1) == nil && len(_rows_of(&v.term)) == 0, "the image and its placement are gone")
}

@(test)
test_s6c_viewer_plays_animations_on_its_own_canvas :: proc(t: ^testing.T) {
	r, v := _open(t)
	defer _close(r, v)
	rig_feed(r, "\x1b_Ga=T,f=32,s=2,v=1,i=7,c=2,r=1,q=2;/wAA/wD/AP8=\x1b\\")
	rig_feed(r, "\x1b_Ga=f,i=7,s=2,v=1,z=50,q=2;AAD/////AP8=\x1b\\")
	rig_feed(r, "\x1b_Ga=a,i=7,s=3,q=2\x1b\\")
	if !_sync(t, r, v, true) do return
	img := _image(&v.term, 7)
	if !testing.expect(t, img != nil && len(img.animation.frames) == 2 && img.animation.state == .Running, "an animated image is installed running") do return
	first := slice.clone(img.pixels, context.temp_allocator)
	testing.expect(t, extension.kitty_animation_tick(img, img.animation.last_tick_ms + 1000), "it plays")
	testing.expect(t, !slice.equal(img.pixels, first) && slice.equal(img.pixels, img.animation.frames[1].pixels), "the canvas shows frame 2")
	// a new epoch defines everything again and keeps the pixels it holds
	ss.sync_new_epoch(&r.sync)
	if !_sync(t, r, v, false) do return
	testing.expect(t, _image(&v.term, 7) != nil, "after an epoch the image is shown from pixels already held")
}
