package state_sync_build

// Kitty images in frames (D10): an Image_Define when an image is new or
// redefined (Kitty_Image.version), never while it plays; placements of the
// active screen by fingerprint, so moved or changed ones are unplaced and
// placed again; an image gone is undefined after its placements.

import "core:hash/xxhash"
import ss ".."
import terminal "../../vt"
import extension "../../vt/extension"

@(private)
_images :: proc(b: ^_Builder) {
	t, s := b.t, b.s
	ks := terminal.terminal_kitty_state(t)
	if ks == nil || .Images not_in s.caps do return
	b.images = make([dynamic]ss.Image_Define, 0, 0, b.allocator)
	b.undefines = make([dynamic]u32, 0, 0, b.allocator)
	for &img in ks.images {
		if !_defined(&img) do continue
		if v, held := s.images[img.id]; held && v == img.version do continue
		d := _define(b, &img)
		append(&b.images, d)
		s.images[img.id] = img.version
		for fr, i in d.frames do s.pixel_src[fr.hash] = {img.id, i if len(img.animation.frames) > 0 else -1, img.version}
	}
	_places(b, ks)
	for id in s.images do if !_has_image(ks, id) do append(&b.undefines, id)
	for id in b.undefines do delete_key(&s.images, id)
}

@(private = "file")
_defined :: proc(img: ^extension.Kitty_Image) -> bool {
	return img.id != 0 && (len(img.pixels) > 0 || len(img.animation.frames) > 0)
}

@(private)
_has_image :: proc(ks: ^extension.Kitty_Extension, id: u32) -> bool {
	for &img in ks.images do if img.id == id && _defined(&img) do return true
	return false
}

@(private = "file")
_define :: proc(b: ^_Builder, img: ^extension.Kitty_Image) -> ss.Image_Define {
	anim := &img.animation
	ch := u8(img.channels)
	frames: []ss.Image_Frame
	if len(anim.frames) == 0 {
		frames = make([]ss.Image_Frame, 1, b.allocator)
		frames[0] = _frame(img.pixels, img.width, img.height, ch)
	} else {
		frames = make([]ss.Image_Frame, len(anim.frames), b.allocator)
		for &f, i in anim.frames {
			// Frames are stored whole and composited: each replaces the canvas.
			frames[i] = _frame(f.pixels, f.width, f.height, 4)
			frames[i].delay_ms, frames[i].composition = u32(max(f.duration_ms, 0)), 1
		}
	}
	d := ss.Image_Define{
		id = img.id, width = u32(img.width), height = u32(img.height), frames = frames,
		anim = u8(anim.state), loops = u32(max(anim.loop_count, 0)), current = u32(max(anim.current_frame, 0)),
	}
	d.hash = _define_hash(d)
	return d
}

@(private = "file")
_frame :: proc(px: []u8, w, h: int, channels: u8) -> ss.Image_Frame {
	return {
		width = u32(w), height = u32(h), channels = channels,
		hash = xxhash.XXH3_64_default(px), size = u32(len(px)), rgba = px,
	}
}

@(private = "file")
_define_hash :: proc(d: ss.Image_Define) -> u64 {
	h := xxhash.XXH3_64_default(_u32s(d.width, d.height, u32(d.anim), d.loops, d.current))
	for f in d.frames {
		h = h * 31 + f.hash
		h ~= xxhash.XXH3_64_default(_u32s(f.delay_ms, f.x, f.y, f.width, f.height, u32(f.composition) | u32(f.channels) << 8))
	}
	return h
}

@(private)
_u32s :: proc(vs: ..u32) -> []u8 {
	buf := make([]u8, len(vs) * 4, context.temp_allocator)
	for v, i in vs do buf[i * 4], buf[i * 4 + 1], buf[i * 4 + 2], buf[i * 4 + 3] = u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24)
	return buf
}

// _places diffs the active screen's placements against what the client holds.
@(private = "file")
_places :: proc(b: ^_Builder, ks: ^extension.Kitty_Extension) {
	t, s := b.t, b.s
	b.places = make([dynamic]ss.Placement, 0, 0, b.allocator)
	b.unplaces = make([dynamic]u32, 0, 0, b.allocator)
	screen: extension.Kitty_Screen = .Alternate if t.parser.in_alt_screen else .Primary
	now := make(map[u32]bool, len(ks.placements), b.allocator)
	for &p in ks.placements {
		if !p.is_active || p.screen != screen || !_has_image(ks, p.image_id) do continue
		_place(b, &now, _placement(t, &p), false)
	}
	virtual := make([dynamic]ss.Placement, 0, 0, b.allocator)
	_virtual_places(t, ks, &virtual)
	for pl in virtual do _place(b, &now, pl, true)
	g := &t.grid
	for id, p in s.places {
		if now[id] do continue
		in_history := p.line < g.scrolled && p.line >= g.scrolled - i64(g.history_count)
		if p.virtual && in_history && _has_image(ks, p.image) do continue
		append(&b.unplaces, id)
	}
	for id in b.unplaces do delete_key(&s.places, id)
}

@(private = "file")
_place :: proc(b: ^_Builder, now: ^map[u32]bool, pl: ss.Placement, virtual: bool) {
	now[pl.id] = true
	if pl.id in b.s.places do return
	append(&b.places, pl)
	b.s.places[pl.id] = {image = pl.image, line = pl.line, virtual = virtual}
}

// _placement: line is the grid line it starts on (stable while output scrolls).
@(private = "file")
_placement :: proc(t: ^terminal.Terminal, p: ^extension.Kitty_Placement) -> ss.Placement {
	pl := ss.Placement{
		image = p.image_id, line = t.grid.scrolled + ss.Line(p.y_row), col = u16(max(p.x_col, 0)),
		cols = u16(max(p.cols, 0)), rows = u16(max(p.rows, 0)), z = i32(p.z_index),
		src = {u32(max(p.src_x, 0)), u32(max(p.src_y, 0)), u32(max(p.src_w, 0)), u32(max(p.src_h, 0))},
		cell_x_offset = u16(max(p.cell_x_offset, 0)), cell_y_offset = u16(max(p.cell_y_offset, 0)),
	}
	key := _u32s(pl.image, p.placement_id, u32(pl.line), u32(pl.line >> 32), u32(pl.col), u32(pl.cols), u32(pl.rows), pl.src[0], pl.src[1], pl.src[2], pl.src[3], u32(pl.z), u32(pl.cell_x_offset), u32(pl.cell_y_offset))
	pl.id = u32(xxhash.XXH3_64_default(key)) | 1 // never 0
	return pl
}

// frame_pixels: the pixels of hash, as sent in a define this epoch; nil once
// the image's pixels changed or it went (a newer define, or an undefine, is
// on its way). A hash names pixels, not a version: an image defined again
// with the same pixels still answers it, since its newer define names the
// same hash and the viewer that asked does not ask again.
frame_pixels :: proc(t: ^terminal.Terminal, s: ^ss.Attach_Sync, hash: u64) -> []u8 {
	src, known := s.pixel_src[hash]
	ks := terminal.terminal_kitty_state(t)
	if !known || ks == nil do return nil
	for &img in ks.images {
		if img.id != src.image do continue
		px: []u8
		if src.frame < 0 do px = img.pixels
		else if src.frame < len(img.animation.frames) do px = img.animation.frames[src.frame].pixels
		if px == nil do continue
		if img.version == src.version do return px
		if xxhash.XXH3_64_default(px) == hash { // only when a define came after the one sent
			s.pixel_src[hash] = {src.image, src.frame, img.version}
			return px
		}
	}
	delete_key(&s.pixel_src, hash)
	return nil
}
