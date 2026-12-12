package state_sync_tests

// Contract test for State Sync v1 images (SS17): IMAGE_DEFINE once per id,
// explicit placements, unplace on delete, and animation frames.

import "core:encoding/base64"
import "core:fmt"
import "core:strings"
import "core:testing"
import ss ".."
import build "../build"
import terminal "../../vt"
import extension "../../vt/extension"

// SS17: IMAGE_DEFINE once per id; PLACE_SET/DEL; placeholder -> explicit
// placement; animated image: all frames + delays sent once, nothing per tick,
// a frame change by the program triggers exactly one new IMAGE_DEFINE.
@(test)
test_ss17_image_define_place_unplace :: proc(t: ^testing.T) {
	r := rig_open(t, 24, 80)
	defer rig_close(r)
	terminal.terminal_register_extension(&r.term, extension.kitty_graphics_extension_make())
	pl, ok := _ss17_define_place(t, r)
	if !ok do return
	if !_ss17_tick_unplace(t, r, pl) do return
	if !_ss17_animated(t, r) do return
	if !_ss17_scroll_keeps_line(t, r) do return
	_ss17_delete_and_epoch(t, r)
}

@(private = "file")
_ss17_define_place :: proc(t: ^testing.T, r: ^Rig) -> (pl: ss.Placement, ok: bool) {
	// transmit a 2x1 RGBA image, then place it at the cursor as placement 5
	rig_feed(r, "\x1b_Ga=t,i=1,f=32,s=2,v=1,q=2;/wAA/wD/AP8=\x1b\\")
	rig_feed(r, "\x1b_Ga=p,i=1,p=5,c=2,r=1,q=2\x1b\\")
	f, sent := rig_pump(t, r)
	if !sent do return
	if !testing.expectf(t, len(f.images) == 1, "want 1 Image_Define, got %d", len(f.images)) do return
	def := f.images[0]
	if !testing.expectf(t, def.id == 1 && def.width == 2 && def.height == 1 && len(def.frames) == 1 && len(def.frames[0].rgba) == 8, "define %v", def) do return
	fr := def.frames[0]
	if !testing.expectf(t, fr.size == 8 && fr.channels == 4 && fr.width == 2 && fr.hash != 0 && def.hash != 0, "frame %v", fr) do return
	if !testing.expectf(t, len(f.places) == 1, "want 1 Placement, got %d", len(f.places)) do return
	pl = f.places[0]
	if !testing.expectf(t, pl.image == 1 && pl.grid == 0 && pl.line == 0 && pl.col == 0 && pl.cols == 2 && pl.rows == 1, "placement %v", pl) do return
	_, has_img := r.mirror.images[1]
	_, has_pl := r.mirror.places[pl.id]
	ok = testing.expect(t, has_img && has_pl, "mirror keeps the define and the placement")
	return
}

@(private = "file")
_ss17_tick_unplace :: proc(t: ^testing.T, r: ^Rig, pl: ss.Placement) -> bool {
	// an unrelated tick re-defines and re-places nothing
	rig_feed(r, "tick\r\n")
	f, ok := rig_pump(t, r)
	if !ok do return false
	if !testing.expectf(t, len(f.images) == 0 && len(f.places) == 0, "tick re-sent %d defines, %d places", len(f.images), len(f.places)) do return false
	// deleting the placement unplaces exactly it; the image stays defined
	rig_feed(r, "\x1b_Ga=d,d=i,i=1,p=5,q=2\x1b\\")
	f2, ok2 := rig_pump(t, r)
	if !ok2 do return false
	found := false
	for u in f2.unplaces {
		if u == pl.id do found = true
	}
	if !testing.expectf(t, found, "unplaces misses placement %d", pl.id) do return false
	_, has_pl := r.mirror.places[pl.id]
	if !testing.expect(t, !has_pl, "the placement is still placed in the mirror") do return false
	_, has_img := r.mirror.images[1]
	return testing.expect(t, has_img, "the define must survive a placement delete")
}

@(private = "file")
_ss17_animated :: proc(t: ^testing.T, r: ^Rig) -> bool {
	// kitty a=T + one a=f frame + a=a: one define with every frame and delay
	rig_feed(r, "\x1b[3;4H\x1b_Ga=T,f=32,s=2,v=1,i=7,c=4,r=2,q=2;/wAA/wD/AP8=\x1b\\")
	rig_feed(r, "\x1b_Ga=f,i=7,r=2,s=2,v=1,c=1,z=50,q=2;AAD/////AP8=\x1b\\")
	rig_feed(r, "\x1b_Ga=a,i=7,s=3,v=2,c=1,z=50,q=2\x1b\\")
	f, ok := rig_pump(t, r)
	if !ok do return false
	if !testing.expectf(t, len(f.images) == 1, "want 1 define, got %d", len(f.images)) do return false
	def := f.images[0]
	if !testing.expectf(t, def.id == 7 && len(def.frames) == 2, "image %d with %d frames", def.id, len(def.frames)) do return false
	if !testing.expectf(t, def.frames[1].delay_ms == 50, "frame 2 delay %d", def.frames[1].delay_ms) do return false
	if !testing.expectf(t, len(f.places) == 1 && f.places[0].image == 7, "want 1 placement of image 7") do return false
	rig_feed(r, "tick\r\n")
	f2, ok2 := rig_pump(t, r)
	if !ok2 do return false
	if !testing.expectf(t, len(f2.images) == 0, "a quiet tick re-sent %d defines", len(f2.images)) do return false
	// the program adds one frame: exactly one new IMAGE_DEFINE, all frames
	rig_feed(r, "\x1b_Ga=f,i=7,s=2,v=1,c=1,z=25,q=2;AAD/////AP8=\x1b\\")
	f3, ok3 := rig_pump(t, r)
	if !ok3 do return false
	if !testing.expectf(t, len(f3.images) == 1, "frame change sent %d defines", len(f3.images)) do return false
	re := f3.images[0]
	if !testing.expectf(t, re.id == 7 && len(re.frames) == 3 && re.frames[2].delay_ms == 25, "re-define %d with %d frames", re.id, len(re.frames)) do return false
	return testing.expectf(t, re.frames[0].hash == def.frames[0].hash && re.hash != def.hash, "frame hashes follow pixels, the define hash follows the define")
}

// Output scrolling the screen moves no placement: its line is a grid line.
@(private = "file")
_ss17_scroll_keeps_line :: proc(t: ^testing.T, r: ^Rig) -> bool {
	before := len(r.mirror.places)
	rig_feed(r, "\x1b[24;1H\r\n\r\n\r\n")
	f, ok := rig_pump(t, r)
	if !ok do return false
	return testing.expectf(t, len(f.places) == 0 && len(f.unplaces) == 0 && len(r.mirror.places) == before, "a scroll re-placed %d, unplaced %d", len(f.places), len(f.unplaces))
}

// Deleting an image unplaces it and then undefines it; a new epoch defines
// and places every image again.
@(private = "file")
_ss17_delete_and_epoch :: proc(t: ^testing.T, r: ^Rig) {
	rig_feed(r, "\x1b_Ga=d,d=I,i=7,q=2\x1b\\")
	f, ok := rig_pump(t, r)
	if !ok do return
	gone := len(f.undefines) == 1 && f.undefines[0] == 7 && len(f.unplaces) == 1
	if !testing.expectf(t, gone, "delete: %d undefines, %d unplaces", len(f.undefines), len(f.unplaces)) do return
	_, held := r.mirror.images[7]
	if !testing.expect(t, !held && len(r.mirror.places) == 0, "the mirror dropped image 7 and its placement") do return
	ss.sync_new_epoch(&r.sync) // as after a Stale_Frame or a restart
	f2, ok2 := rig_pump(t, r)
	if !ok2 do return
	testing.expectf(t, len(f2.images) == 1 && f2.images[0].id == 1, "a new epoch defined %d images", len(f2.images))
	_, again := r.mirror.images[1]
	testing.expect(t, again, "the mirror holds image 1 again after the epoch")
}

// SS17, placeholders: U+10EEEE cells (image id in the colour, row and column
// in diacritics, missing ones continued from the left) become explicit
// placements, one per run, showing exactly their part of the image; scrolled
// into history they stay, deleted image they go.
@(test)
test_ss17_placeholders_become_placements :: proc(t: ^testing.T) {
	r := rig_open(t, 6, 20)
	defer rig_close(r)
	terminal.terminal_register_extension(&r.term, extension.kitty_graphics_extension_make())
	// a 4x2 image over a 2x2-cell virtual placement
	rig_feed(r, "\x1b_Ga=T,U=1,i=5,f=32,s=4,v=2,c=2,r=2,q=2;AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=\x1b\\")
	// row 0 at (2,3): both diacritics, then a cell that continues it;
	// row 1 at (3,3): only the row diacritic, then a bare cell
	rig_feed(r, "\x1b[3;4H\x1b[38;5;5m\U0010EEEE̅̅\U0010EEEE")
	rig_feed(r, "\x1b[4;4H\U0010EEEE̍\U0010EEEE\x1b[39m")
	f, ok := rig_pump(t, r)
	if !ok do return
	if !testing.expectf(t, len(f.places) == 2, "want 2 placements, got %d: %v", len(f.places), f.places) do return
	for p in f.places {
		row := int(p.line)
		testing.expectf(t, p.image == 5 && p.col == 3 && p.cols == 2 && p.rows == 1 && (row == 2 || row == 3), "placement %v", p)
		want_y := u32(row - 2)
		testing.expectf(t, p.src == {0, want_y, 4, 1}, "line %d shows %v of the image", row, p.src)
	}
	// a quiet tick changes nothing
	rig_feed(r, "\x1b[1;1Hx")
	f2, ok2 := rig_pump(t, r)
	if !ok2 || !testing.expectf(t, len(f2.places) == 0 && len(f2.unplaces) == 0, "a tick re-placed %d, unplaced %d", len(f2.places), len(f2.unplaces)) do return
	// scrolled into history the placements stay
	rig_feed(r, "\x1b[6;1H\r\n\r\n\r\n\r\n\r\n")
	f3, ok3 := rig_pump(t, r)
	if !ok3 || !testing.expectf(t, len(f3.unplaces) == 0 && len(r.mirror.places) == 2, "history: %d unplaced, %d held", len(f3.unplaces), len(r.mirror.places)) do return
	// deleting the image unplaces them
	rig_feed(r, "\x1b_Ga=d,d=I,i=5,q=2\x1b\\")
	f4, ok4 := rig_pump(t, r)
	if !ok4 do return
	testing.expectf(t, len(f4.unplaces) == 2 && len(r.mirror.places) == 0, "delete: %d unplaced, %d held", len(f4.unplaces), len(r.mirror.places))
}

// A full-size placeholder image: every cell its own cluster (4800 of them),
// far past what a small cluster pool holds; every row becomes one placement.
@(test)
test_ss17_large_placeholder_image :: proc(t: ^testing.T) {
	C, R :: 120, 40
	r := rig_open(t, R, C)
	defer rig_close(r)
	terminal.terminal_register_extension(&r.term, extension.kitty_graphics_extension_make())
	px := make([]u8, C * R * 4, context.temp_allocator)
	head := fmt.tprintf("\x1b_Ga=T,U=1,i=6,f=32,s=%d,v=%d,c=%d,r=%d,q=2;%s\x1b\\", C, R, C, R, base64.encode(px, allocator = context.temp_allocator))
	rig_feed(r, head)
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "\x1b[38;5;6m")
	for row in 0 ..< R {
		fmt.sbprintf(&b, "\x1b[%d;1H", row + 1)
		for col in 0 ..< C {
			strings.write_rune(&b, extension.KITTY_PLACEHOLDER)
			strings.write_rune(&b, extension.KITTY_DIACRITICS[row])
			strings.write_rune(&b, extension.KITTY_DIACRITICS[col])
		}
	}
	rig_feed(r, strings.to_string(b))
	f, ok := rig_pump(t, r)
	if !ok do return
	if !testing.expectf(t, len(f.places) == R, "want %d placements, got %d", R, len(f.places)) do return
	for p in f.places do testing.expectf(t, p.image == 6 && p.col == 0 && p.cols == C && p.src == {0, u32(p.line), C, 1}, "placement %v", p)
}

// A viewer asks for a hash its last define named; the program defined the
// image again, with the same pixels, before the core built the next frame.
// That define names the same hash, so the viewer does not ask again: the
// core must answer by the pixels' hash, not drop the ask because the
// image's version moved on (it then never reached the viewer).
@(test)
test_pixels_of_a_hash_survive_a_same_content_redefine :: proc(t: ^testing.T) {
	r := rig_open(t, 24, 80)
	defer rig_close(r)
	terminal.terminal_register_extension(&r.term, extension.kitty_graphics_extension_make())
	img := "\x1b_Ga=T,i=1,f=32,s=2,v=1,c=2,r=1,q=2;/wAA/wD/AP8=\x1b\\"
	rig_feed(r, img)
	f, ok := rig_pump(t, r)
	if !ok || !testing.expect(t, len(f.images) == 1 && len(f.images[0].frames) == 1, "one define") do return
	h := f.images[0].frames[0].hash
	rig_feed(r, img) // a newer version, the same pixels, no frame yet
	px := build.frame_pixels(&r.term, &r.sync, h)
	testing.expectf(t, len(px) == 8, "the pixels of %x are still there: got %d bytes", h, len(px))
	// different pixels under the same id: the old hash is gone for good
	rig_feed(r, "\x1b_Ga=T,i=1,f=32,s=2,v=1,c=2,r=1,q=2;AP8A/wD/AP8=\x1b\\")
	testing.expect(t, build.frame_pixels(&r.term, &r.sync, h) == nil, "changed pixels answer nothing")
}
