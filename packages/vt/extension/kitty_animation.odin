package terminal_extension

import "base:runtime"

Kitty_Anim_State :: enum {
	Stopped = 1,
	Loading = 2,
	Running = 3,
}

// Kitty_Frame: one whole, already composited frame of the image's size.
Kitty_Frame :: struct {
	frame_num:   int,
	duration_ms: int, // 0 = gapless
	pixels:      []u8,
	width:       int,
	height:      int,
}

Kitty_Animation :: struct {
	frames:        [dynamic]Kitty_Frame,
	current_frame: int,
	state:         Kitty_Anim_State,
	loop_count:    int,
	current_loop:  int,
	last_tick_ms:  i64,
}

kitty_animation_destroy :: proc(anim: ^Kitty_Animation, allocator: runtime.Allocator) {
	for i in 0..<len(anim.frames) {
		f := &anim.frames[i]
		if len(f.pixels) > 0 do delete(f.pixels, allocator)
	}
	delete(anim.frames)
	anim^ = {}
}

_kitty_ensure_anim_initialized :: proc(state: ^Kitty_Extension, img: ^Kitty_Image) {
	if img.animation.frames == nil {
		img.animation.frames = make([dynamic]Kitty_Frame, 0, 8, state.allocator)
		if len(img.pixels) > 0 && _kitty_reclaim_pixels(state, len(img.pixels)) &&
		   _kitty_account_reserve(state, len(img.pixels)) {
			base_px := make([]u8, len(img.pixels), state.allocator)
			copy(base_px, img.pixels)
			append(&img.animation.frames, Kitty_Frame{
				frame_num   = 1,
				duration_ms = 0, // spec: "The root frame defaults to zero gap."
				pixels      = base_px,
				width       = img.width,
				height      = img.height,
			})
			_kitty_bump(state, img)
		}
	}
}

// _kitty_handle_frame stores a frame as a whole canvas of the image's size
// (spec, "Transferring animation frame data"): the canvas starts as frame c,
// or as colour Y (default transparent black) for a new frame, or as frame r
// when r edits an existing one; the w×h data is then written at x,y, blended
// over it (X=0) or overwriting it (X=1). Frames are kept composited, so the
// renderer, painter and state sync only ever see whole frames.
_kitty_handle_frame :: proc(
	state: ^Kitty_Extension,
	term: rawptr,
	img: ^Kitty_Image,
	pixels: []u8,
	w, h: int,
	resolved_frame := 0,
) -> (ok: bool) {
	if state == nil || img == nil || len(pixels) == 0 do return false
	defer delete(pixels, state.allocator)
	if w > img.width || h > img.height {
		_kitty_respond_error(state, term, img.id, .Invalid_Request, frame_num = resolved_frame)
		return false
	}
	_kitty_ensure_anim_initialized(state, img)

	size := img.width * img.height * 4
	edit := -1
	if state.current_frame_num > 0 {
		for f, i in img.animation.frames do if f.frame_num == state.current_frame_num do edit = i
	}
	if edit < 0 && (len(img.animation.frames) >= KITTY_MAX_ANIM_FRAMES || !_kitty_reclaim_pixels(state, size) ||
	   !_kitty_account_reserve(state, size)) {
		_kitty_respond_error(state, term, img.id, .Out_Of_Space, frame_num = resolved_frame)
		return false
	}

	canvas: []u8
	if edit >= 0 {
		canvas = img.animation.frames[edit].pixels
	} else {
		canvas = make([]u8, size, state.allocator)
		base := -1
		if state.current_base_frame > 0 {
			for f, i in img.animation.frames do if f.frame_num == state.current_base_frame do base = i
		}
		if base >= 0 && len(img.animation.frames[base].pixels) == size {
			copy(canvas, img.animation.frames[base].pixels)
		} else if bg := state.current_frame_bg; bg != 0 {
			rgba := [4]u8{u8(bg >> 24), u8(bg >> 16), u8(bg >> 8), u8(bg)}
			for i := 0; i < size; i += 4 do copy(canvas[i:i + 4], rgba[:])
		}
	}
	_kitty_compose(canvas, img.width, img.height, pixels, w, h, state.current_src_x, state.current_src_y, state.current_composition == 1)

	if edit >= 0 {
		if state.current_gap != 0 do img.animation.frames[edit].duration_ms = _kitty_gap(state.current_gap)
	} else {
		append(&img.animation.frames, Kitty_Frame{
			frame_num   = len(img.animation.frames) + 1,
			duration_ms = _kitty_gap(state.current_gap) if state.current_gap != 0 else 40,
			pixels      = canvas,
			width       = img.width,
			height      = img.height,
		})
	}
	if edit >= 0 && edit == img.animation.current_frame do _kitty_apply_active_frame(img)
	_kitty_bump(state, img)

	if len(img.animation.frames) > 1 && img.animation.state == nil {
		img.animation.state = .Running
		img.animation.last_tick_ms = _kitty_now(state)
	}
	return true
}

// _kitty_gap: z > 0 is the gap in ms; a negative z makes a gapless frame.
@(private = "file")
_kitty_gap :: proc(z: int) -> int {
	return z if z > 0 else 0
}

// _kitty_compose writes the sw×sh RGBA src at (x, y) of the cw×ch canvas,
// clipped to it: straight alpha "over", or a plain copy when overwrite.
@(private = "file")
_kitty_compose :: proc(canvas: []u8, cw, ch: int, src: []u8, sw, sh, x, y: int, overwrite: bool) {
	if cw <= 0 || ch <= 0 || sw <= 0 || sh <= 0 do return
	if i64(len(canvas)) < i64(cw) * i64(ch) * 4 || i64(len(src)) < i64(sw) * i64(sh) * 4 do return
	for row in 0..<sh {
		cy := i64(y) + i64(row)
		if cy < 0 || cy >= i64(ch) do continue
		for col in 0..<sw {
			cx := i64(x) + i64(col)
			if cx < 0 || cx >= i64(cw) do continue
			s := src[(row * sw + col) * 4:][:4]
			d := canvas[(int(cy) * cw + int(cx)) * 4:][:4]
			if overwrite || s[3] == 255 {
				copy(d, s)
				continue
			}
			if s[3] == 0 do continue
			sa, da := u32(s[3]), u32(d[3])
			out_a := sa + da * (255 - sa) / 255
			for k in 0..<3 {
				d[k] = u8((u32(s[k]) * sa + u32(d[k]) * da * (255 - sa) / 255) / max(out_a, 1))
			}
			d[3] = u8(out_a)
		}
	}
}

// _kitty_handle_compose runs a=c (spec, "Composing animation frames"; kitty/graphics.c:2435-2520).
// Composes a w×h rectangle from source frame r at (X, Y) onto destination frame c at (x, y),
// alpha-blended (C=0) or overwritten (C=1). All rect bounds are checked in i64 before indexing.
_kitty_handle_compose :: proc(state: ^Kitty_Extension, img: ^Kitty_Image) -> Kitty_Error_Code {
	if state == nil || img == nil do return .Not_Found
	if img.is_indexed do return .Invalid_Request

	total_frames := len(img.animation.frames) if len(img.animation.frames) > 0 else 1
	src_num := state.current_frame_num
	dst_num := state.current_base_frame
	if src_num < 1 || src_num > total_frames || dst_num < 1 || dst_num > total_frames {
		return .Not_Found
	}

	img_w := i64(img.width)
	img_h := i64(img.height)
	if img_w <= 0 || img_h <= 0 do return .Invalid_Request

	w := i64(state.current_src_w) if state.current_src_w > 0 else img_w
	h := i64(state.current_src_h) if state.current_src_h > 0 else img_h
	dst_x := i64(state.current_src_x)
	dst_y := i64(state.current_src_y)
	src_x := i64(state.current_offset_x)
	src_y := i64(state.current_offset_y)

	if w <= 0 || h <= 0 || dst_x < 0 || dst_y < 0 || src_x < 0 || src_y < 0 do return .Invalid_Request
	if dst_x + w > img_w || dst_y + h > img_h do return .Invalid_Request
	if src_x + w > img_w || src_y + h > img_h do return .Invalid_Request

	if src_num == dst_num {
		x_overlaps := max(src_x, dst_x) < min(src_x, dst_x) + w
		y_overlaps := max(src_y, dst_y) < min(src_y, dst_y) + h
		if x_overlaps && y_overlaps do return .Invalid_Request
	}

	_kitty_ensure_anim_initialized(state, img)
	src_idx := src_num - 1
	dst_idx := dst_num - 1
	if src_idx >= len(img.animation.frames) || dst_idx >= len(img.animation.frames) {
		return .Out_Of_Space
	}

	src_px := img.animation.frames[src_idx].pixels
	dst_px := img.animation.frames[dst_idx].pixels
	need_bytes := img_w * img_h * 4
	if i64(len(src_px)) < need_bytes || i64(len(dst_px)) < need_bytes do return .Invalid_Request

	overwrite := state.current_composition == 1
	stride := int(img_w)
	rw, rh := int(w), int(h)
	sx0, sy0 := int(src_x), int(src_y)
	dx0, dy0 := int(dst_x), int(dst_y)

	for row in 0 ..< rh {
		for col in 0 ..< rw {
			s := src_px[((sy0 + row) * stride + (sx0 + col)) * 4:][:4]
			d := dst_px[((dy0 + row) * stride + (dx0 + col)) * 4:][:4]
			if overwrite || s[3] == 255 {
				copy(d, s)
				continue
			}
			if s[3] == 0 do continue
			sa, da := u32(s[3]), u32(d[3])
			out_a := sa + da * (255 - sa) / 255
			for k in 0 ..< 3 {
				d[k] = u8((u32(s[k]) * sa + u32(d[k]) * da * (255 - sa) / 255) / max(out_a, 1))
			}
			d[3] = u8(out_a)
		}
	}

	if dst_idx == img.animation.current_frame do _kitty_apply_active_frame(img)
	_kitty_bump(state, img)
	img.gpu_dirty = true
	return .None
}

// _kitty_handle_delete_frame runs a=d with d=f/F (kitty/graphics.c:2287-2339,3056-3064).
// Deletes 1-based frame r (r=0 -> 1; r > count -> last). When only the root frame
// remains, d=f is a no-op and d=F deletes the entire image and its placements.
_kitty_handle_delete_frame :: proc(state: ^Kitty_Extension, img_id, img_num: u32, frame_num: int, free_empty: bool) {
	if state == nil || (img_id == 0 && img_num == 0) do return
	img := _kitty_find_image(state, img_id) if img_id > 0 else _kitty_find_image_by_number(state, img_num)
	if img == nil do return

	if len(img.animation.frames) <= 1 {
		if free_empty {
			for &pl in state.placements {
				if pl.is_active && pl.image_id == img.id do pl.is_active = false
			}
			_kitty_delete_image_slot(state, img)
		}
		return
	}

	target := min(len(img.animation.frames), frame_num)
	if target <= 0 do target = 1
	removed_idx := target - 1

	victim := &img.animation.frames[removed_idx]
	if len(victim.pixels) > 0 {
		_kitty_account_release(state, len(victim.pixels))
		delete(victim.pixels, state.allocator)
	}
	ordered_remove(&img.animation.frames, removed_idx)
	for &f, i in img.animation.frames do f.frame_num = i + 1

	if img.animation.current_frame >= len(img.animation.frames) {
		img.animation.current_frame = len(img.animation.frames) - 1
		_kitty_apply_active_frame(img)
	} else if img.animation.current_frame > removed_idx {
		img.animation.current_frame -= 1
	} else if img.animation.current_frame == removed_idx {
		_kitty_apply_active_frame(img)
	}

	_kitty_bump(state, img)
	img.gpu_dirty = true
}

_kitty_handle_anim_ctrl :: proc(state: ^Kitty_Extension, img: ^Kitty_Image) {
	if state == nil || img == nil do return
	defer _kitty_bump(state, img) // how it plays is part of the definition
	if state.current_anim_state >= 1 && state.current_anim_state <= 3 {
		old_state := img.animation.state
		img.animation.state = Kitty_Anim_State(state.current_anim_state)
		if img.animation.state != .Stopped && (old_state == .Stopped || img.animation.last_tick_ms == 0) {
			img.animation.last_tick_ms = _kitty_now(state)
		}
		img.animation.current_loop = 0
	}
	// v: 0 is ignored, 1 loops forever, n plays n-1 loops (loop_count 0 = forever).
	if state.current_anim_loops > 0 {
		img.animation.loop_count = state.current_anim_loops - 1
		img.animation.current_loop = 0
	}
	if state.current_edit_frame > 0 && state.current_gap != 0 {
		for &f in img.animation.frames do if f.frame_num == state.current_edit_frame do f.duration_ms = _kitty_gap(state.current_gap)
	}
	if state.current_frame_num > 0 {
		target_idx := state.current_frame_num - 1
		if target_idx >= 0 && target_idx < len(img.animation.frames) {
			img.animation.current_frame = target_idx
			_kitty_apply_active_frame(img)
		}
	}
}

_kitty_apply_active_frame :: proc(img: ^Kitty_Image) {
	if len(img.animation.frames) == 0 do return
	idx := img.animation.current_frame
	if idx < 0 || idx >= len(img.animation.frames) do return

	f := &img.animation.frames[idx]
	if len(f.pixels) == len(img.pixels) {
		copy(img.pixels, f.pixels)
	}
	img.gpu_dirty = true
}

@(private = "file")
_kitty_anim_has_timed_frame :: proc(frames: []Kitty_Frame) -> bool {
	for &f in frames do if f.duration_ms > 0 do return true
	return false
}

@(private = "file")
_kitty_loading_has_next_timed_frame :: proc(frames: []Kitty_Frame, cur_idx: int) -> bool {
	for i in cur_idx + 1 ..< len(frames) {
		if frames[i].duration_ms > 0 do return true
	}
	return false
}

// kitty_animation_due_ms returns the unix-ms timestamp when img's animation
// next needs to advance, mirroring kitty_animation_tick without mutating img.
// ok=false when stopped, single-frame, out-of-range, all-gapless (kitty
// graphics.c:2384-2388), or .Loading with no timed frame after current_frame.
// last_tick_ms == 0 means due immediately (returns 0, true).
kitty_animation_due_ms :: proc(img: ^Kitty_Image) -> (due_ms: i64, ok: bool) {
	if img == nil || (img.animation.state != .Running && img.animation.state != .Loading) || len(img.animation.frames) <= 1 {
		return 0, false
	}
	cur_idx := img.animation.current_frame
	if cur_idx < 0 || cur_idx >= len(img.animation.frames) do return 0, false
	if !_kitty_anim_has_timed_frame(img.animation.frames[:]) do return 0, false
	if img.animation.state == .Loading && !_kitty_loading_has_next_timed_frame(img.animation.frames[:], cur_idx) {
		return 0, false
	}
	if img.animation.last_tick_ms == 0 do return 0, true
	gap := max(i64(0), i64(img.animation.frames[cur_idx].duration_ms))
	return img.animation.last_tick_ms + gap, true
}

kitty_animation_tick :: proc(img: ^Kitty_Image, now_ms: i64) -> bool {
	due_ms, ok := kitty_animation_due_ms(img)
	if !ok || now_ms < due_ms do return false

	n := len(img.animation.frames)
	next_idx := img.animation.current_frame
	exhausted := false
	for _ in 0 ..< n {
		next_idx = (next_idx + 1) % n
		if next_idx == 0 {
			if img.animation.state == .Loading do return false
			if img.animation.loop_count > 0 {
				img.animation.current_loop += 1
				if img.animation.current_loop >= img.animation.loop_count {
					img.animation.state = .Stopped
					exhausted = true
					break
				}
			}
		}
		if img.animation.frames[next_idx].duration_ms > 0 do break
	}
	img.animation.last_tick_ms = now_ms
	if exhausted do return true

	img.animation.current_frame = next_idx
	_kitty_apply_active_frame(img)
	return true
}

// _kitty_now: the embedder's clock (Terminal.now_ms), 0 when unknown; 0 makes
// the animation due at once (kitty_animation_due_ms).
@(private = "file")
_kitty_now :: proc(state: ^Kitty_Extension) -> i64 {
	return state.clock^ if state != nil && state.clock != nil else 0
}
