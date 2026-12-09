package state_sync_cells

// Images in a viewer (D10). A define waits until the pixels of all its frames
// are held, then goes into the viewer Terminal's kitty extension, borrowing
// them; placements are seated again on every frame from their grid line, so
// scrolling needs nothing from the core. Pixels are held once per hash, as
// the viewer got them: heap bytes or a read-only mapping. Only pixels a
// define asks for are kept, and only while one does.

import "base:runtime"
import "core:sys/posix"
import ss ".."
import terminal "../../../src/core/terminal"
import extension "../../../src/core/terminal/extension"

Pixels :: struct {
	bytes:  []u8,
	mapped: bool, // munmap on release, else Image_Store.allocator frees it
}

Image_Store :: struct {
	defines:   map[u32]ss.Image_Define, // frames copied, without rgba
	installed: map[u32]u64,             // image → define hash in the kitty extension
	places:    map[u32]ss.Placement,
	pixels:    map[u64]Pixels,
	allocator: runtime.Allocator, // of copied frames and heap pixels
}

@(private)
_images_init :: proc(s: ^Image_Store, allocator := context.allocator) {
	s.allocator = allocator
	s.defines = make(map[u32]ss.Image_Define, allocator)
	s.installed = make(map[u32]u64, allocator)
	s.places = make(map[u32]ss.Placement, allocator)
	s.pixels = make(map[u64]Pixels, allocator)
}

@(private)
_images_destroy :: proc(cm: ^Cell_Mirror) {
	s := &cm.images
	_uninstall_all(cm)
	for _, d in s.defines do delete(d.frames, s.allocator)
	for _, p in s.pixels do _release(s, p)
	delete(s.defines)
	delete(s.installed)
	delete(s.places)
	delete(s.pixels)
}

// cells_add_pixels hands the store the pixels of hash. false = no define
// asks for them, or their size is not the frame's: they were released.
cells_add_pixels :: proc(cm: ^Cell_Mirror, hash: u64, px: Pixels) -> bool {
	s := &cm.images
	fr, wanted := _frame_of(s, hash)
	if !wanted || u32(len(px.bytes)) != fr.size || int(fr.size) != int(fr.width) * int(fr.height) * int(fr.channels) {
		_release(s, px)
		return false
	}
	if old, held := s.pixels[hash]; held do _release(s, old) // the same bytes again: keep the newer
	s.pixels[hash] = px
	_install_ready(cm)
	_seat_places(cm)
	return true
}

// cells_pixel_size: the size of the pixels of hash, wanted = a define asks
// for them and the store lacks them (so a receiver knows what to accept).
cells_pixel_size :: proc(cm: ^Cell_Mirror, hash: u64) -> (size: int, wanted: bool) {
	s := &cm.images
	if _, held := s.pixels[hash]; held do return 0, false
	fr := _frame_of(s, hash) or_return
	return int(fr.size), true
}

// cells_pixels_wanted appends the hashes defines ask for and the store lacks.
cells_pixels_wanted :: proc(cm: ^Cell_Mirror, out: ^[dynamic]u64) {
	s := &cm.images
	for _, d in s.defines do for f in d.frames {
		if _, held := s.pixels[f.hash]; !held do append(out, f.hash)
	}
}

@(private)
_images_apply :: proc(cm: ^Cell_Mirror, f: ^ss.Frame, new_epoch: bool) {
	s := &cm.images
	if new_epoch {
		_uninstall_all(cm)
		for _, d in s.defines do delete(d.frames, s.allocator)
		clear(&s.defines)
		clear(&s.places)
	}
	for d in f.images {
		if old, held := s.defines[d.id]; held do delete(old.frames, s.allocator)
		kept := d
		kept.frames = make([]ss.Image_Frame, len(d.frames), s.allocator)
		for fr, i in d.frames do kept.frames[i] = fr
		for &fr in kept.frames do fr.rgba = nil
		s.defines[d.id] = kept
	}
	for id in f.unplaces do delete_key(&s.places, id)
	for id in f.undefines {
		_uninstall(cm, id)
		if old, held := s.defines[id]; held do delete(old.frames, s.allocator)
		delete_key(&s.defines, id)
	}
	for p in f.places do s.places[p.id] = p
	if new_epoch || len(f.images) > 0 || len(f.undefines) > 0 {
		_install_ready(cm)
		_drop_unwanted(s)
	}
	if new_epoch || len(s.places) > 0 || len(f.unplaces) > 0 do _seat_places(cm)
}

// _install_ready installs every define whose pixels are all held and that
// the kitty extension does not hold as it is.
@(private = "file")
_install_ready :: proc(cm: ^Cell_Mirror) {
	s := &cm.images
	ks := terminal.terminal_kitty_state(cm.term)
	if ks == nil do return
	for id, d in s.defines {
		if h, held := s.installed[id]; held && h == d.hash do continue
		frames := make([]extension.Kitty_Frame, len(d.frames), context.temp_allocator)
		ready := true
		for fr, i in d.frames {
			px, held := s.pixels[fr.hash]
			if !held || fr.channels != 4 {
				ready = false
				break
			}
			frames[i] = {
				frame_num = i + 1, duration_ms = int(fr.delay_ms), pixels = px.bytes,
				width = int(fr.width), height = int(fr.height),
			}
		}
		if !ready do continue
		mi := extension.Kitty_Mirror_Image{
			id = id, width = int(d.width), height = int(d.height), frames = frames,
			anim = d.anim, loops = int(d.loops), current = int(d.current),
		}
		if extension.kitty_image_mirror(ks, mi) do s.installed[id] = d.hash
	}
}

// _seat_places gives the kitty extension every placement of an installed
// image, at its row on the screen now.
@(private = "file")
_seat_places :: proc(cm: ^Cell_Mirror) {
	s, t := &cm.images, cm.term
	ks := terminal.terminal_kitty_state(t)
	if ks == nil do return
	screen: extension.Kitty_Screen = .Alternate if t.parser.in_alt_screen else .Primary
	seated := make([dynamic]extension.Kitty_Placement, 0, len(s.places), context.temp_allocator)
	for _, p in s.places {
		if _, held := s.installed[p.image]; !held || p.grid != 0 do continue
		append(&seated, extension.Kitty_Placement{
			image_id = p.image, placement_id = p.id, x_col = int(p.col), y_row = int(p.line - t.grid.scrolled),
			cols = int(p.cols), rows = int(p.rows), z_index = int(p.z), screen = screen, is_active = true,
			src_x = int(p.src[0]), src_y = int(p.src[1]), src_w = int(p.src[2]), src_h = int(p.src[3]),
			cell_x_offset = int(p.cell_x_offset), cell_y_offset = int(p.cell_y_offset),
		})
	}
	extension.kitty_placements_mirror(ks, seated[:])
}

@(private = "file")
_uninstall :: proc(cm: ^Cell_Mirror, id: u32) {
	if _, held := cm.images.installed[id]; !held do return
	extension.kitty_image_unmirror(terminal.terminal_kitty_state(cm.term), id)
	delete_key(&cm.images.installed, id)
}

@(private = "file")
_uninstall_all :: proc(cm: ^Cell_Mirror) {
	ks := terminal.terminal_kitty_state(cm.term)
	for id in cm.images.installed do extension.kitty_image_unmirror(ks, id)
	clear(&cm.images.installed)
}

// _drop_unwanted releases pixels no define asks for any more (installed
// images only borrow pixels their define asks for).
@(private = "file")
_drop_unwanted :: proc(s: ^Image_Store) {
	gone := make([dynamic]u64, 0, 0, context.temp_allocator)
	for h in s.pixels do if _, wanted := _frame_of(s, h); !wanted do append(&gone, h)
	for h in gone {
		_release(s, s.pixels[h])
		delete_key(&s.pixels, h)
	}
}

@(private = "file")
_frame_of :: proc(s: ^Image_Store, hash: u64) -> (ss.Image_Frame, bool) {
	for _, d in s.defines do for f in d.frames do if f.hash == hash do return f, true
	return {}, false
}

@(private = "file")
_release :: proc(s: ^Image_Store, p: Pixels) {
	if len(p.bytes) == 0 do return
	if p.mapped do posix.munmap(raw_data(p.bytes), uint(len(p.bytes)))
	else do delete(p.bytes, s.allocator)
}
