package terminal_extension

// Images and placements as a state-sync viewer mirrors them from the core
// (D10): the viewer parses no kitty commands; it installs what the core
// defined, with pixels it holds itself (Kitty_Image.borrowed), and replaces
// every placement at once.

// Kitty_Mirror_Image: one image as the core defined it. frames[i].pixels are
// the caller's and must stay valid until kitty_image_unmirror.
Kitty_Mirror_Image :: struct {
	id:            u32,
	width, height: int,
	anim:          u8, // 0 = still, else Kitty_Anim_State
	loops:         int,
	current:       int,
	frames:        []Kitty_Frame,
}

// kitty_image_mirror installs mi in place of any image with its id; false =
// no slot is free or a frame is not RGBA of its size.
kitty_image_mirror :: proc(state: ^Kitty_Extension, mi: Kitty_Mirror_Image) -> bool {
	if state == nil || mi.id == 0 || len(mi.frames) == 0 || !kitty_dims_valid(mi.width, mi.height) do return false
	if len(mi.frames) == 1 && (mi.frames[0].width != mi.width || mi.frames[0].height != mi.height) do return false
	for f in mi.frames do if f.width <= 0 || f.height <= 0 || len(f.pixels) < f.width * f.height * 4 do return false
	kitty_image_unmirror(state, mi.id)
	img: ^Kitty_Image
	for &slot in state.images do if slot.id == 0 {
		img = &slot
		break
	}
	if img == nil do return false
	// The renderer owns the slot's GPU objects and reuses them.
	img^ = {
		id = mi.id, width = mi.width, height = mi.height, channels = 4, borrowed = true, is_active = true, gpu_dirty = true,
		gpu_texture = img.gpu_texture, gpu_view = img.gpu_view, gpu_group = img.gpu_group,
	}
	_kitty_bump(state, img)
	if mi.anim == 0 && len(mi.frames) == 1 {
		img.pixels = mi.frames[0].pixels
		return true
	}
	// Playing copies a frame onto the image: that canvas is ours.
	cur := clamp(mi.current, 0, len(mi.frames) - 1)
	img.pixels = make([]u8, mi.width * mi.height * 4, state.allocator)
	img.animation.frames = make([dynamic]Kitty_Frame, len(mi.frames), state.allocator)
	copy(img.animation.frames[:], mi.frames)
	img.animation.current_frame, img.animation.loop_count = cur, mi.loops
	if mi.anim >= 1 && mi.anim <= 3 do img.animation.state = Kitty_Anim_State(mi.anim)
	_kitty_apply_active_frame(img)
	return true
}

// kitty_image_unmirror drops a mirrored image and its placements.
kitty_image_unmirror :: proc(state: ^Kitty_Extension, id: u32) {
	if state == nil do return
	for &img in state.images do if img.id == id && img.borrowed do _kitty_unmirror_slot(state, &img)
	for i := len(state.placements) - 1; i >= 0; i -= 1 {
		if state.placements[i].image_id == id do ordered_remove(&state.placements, i)
	}
}

// kitty_placements_mirror replaces every placement with places.
kitty_placements_mirror :: proc(state: ^Kitty_Extension, places: []Kitty_Placement) {
	if state == nil do return
	clear(&state.placements)
	append(&state.placements, ..places)
}

// _kitty_unmirror_slot frees only what the extension allocated: the canvas
// of an animated image and the frame list, never the borrowed pixels.
_kitty_unmirror_slot :: proc(state: ^Kitty_Extension, img: ^Kitty_Image) {
	if len(img.animation.frames) > 0 {
		delete(img.pixels, state.allocator)
		delete(img.animation.frames)
	}
	img^ = {gpu_texture = img.gpu_texture, gpu_view = img.gpu_view, gpu_group = img.gpu_group, gpu_dirty = true}
}
