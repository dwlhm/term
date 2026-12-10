package terminal_extension

Kitty_Placement :: struct {
	image_id:            u32,
	placement_id:        u32,
	uid:                 u64, // unique internal id (stable across updates to the same i,p)
	parent_uid:          u64, // 0 = root placement; >0 = relative to parent placement uid
	parent_image_id:     u32,
	parent_placement_id: u32,
	offset_x, offset_y:  int, // H, V cell offsets from parent's top-left cell
	x_col, y_row:        int,
	cols, rows:          int,
	src_x, src_y:        int,
	src_w, src_h:        int,
	cell_x_offset:       int,
	cell_y_offset:       int,
	z_index:             int,
	screen:              Kitty_Screen,
	is_active:           bool,
}

_kitty_find_image :: proc(state: ^Kitty_Extension, img_id: u32) -> ^Kitty_Image {
	if state == nil do return nil
	for i in 0..<MAX_KITTY_IMAGES {
		img := &state.images[i]
		if (img_id > 0 && img.id == img_id) || (img_id == 0 && (img.is_active || img.id != 0)) {
			return img
		}
	}
	return nil
}

// _kitty_find_image_by_number returns the newest image carrying image_number == img_num
// (spec: "will act on only the newest image with that number").
_kitty_find_image_by_number :: proc(state: ^Kitty_Extension, img_num: u32) -> ^Kitty_Image {
	if state == nil || img_num == 0 do return nil
	newest: ^Kitty_Image = nil
	for i in 0..<MAX_KITTY_IMAGES {
		img := &state.images[i]
		if img.id != 0 && img.image_number == img_num {
			if newest == nil || img.created_seq > newest.created_seq {
				newest = img
			}
		}
	}
	return newest
}

@(private = "file")
_kitty_cell_size :: proc(state: ^Kitty_Extension, term: rawptr) -> (cw, ch_px: int) {
	cw, ch_px = 19, 43
	if state.cell_size_provider != nil && term != nil {
		pw, ph := state.cell_size_provider(term)
		if pw > 0 do cw, ch_px = pw, ph
	}
	return
}

_kitty_calculate_span :: proc(
	state: ^Kitty_Extension,
	img: ^Kitty_Image,
	term: rawptr,
) -> (cols, rows: int) {
	cw, ch_px := _kitty_cell_size(state, term)
	ref_w := state.current_src_w if state.current_src_w > 0 else img.width
	ref_h := state.current_src_h if state.current_src_h > 0 else img.height
	if ref_w <= 0 do ref_w = 1
	if ref_h <= 0 do ref_h = 1

	req_c := state.current_cols if state.current_cols > 0 else img.cols
	req_r := state.current_rows if state.current_rows > 0 else img.rows

	if req_c > 0 && req_r > 0 {
		return req_c, req_r
	}

	aspect := f32(ref_w) / f32(ref_h)

	if req_c > 0 {
		h_px := (f32(req_c) * f32(cw)) / aspect
		rows = max(1, int((h_px + f32(ch_px) - 1.0) / f32(ch_px)))
		return req_c, rows
	}

	if req_r > 0 {
		w_px := (f32(req_r) * f32(ch_px)) * aspect
		cols = max(1, int((w_px + f32(cw) - 1.0) / f32(cw)))
		return cols, req_r
	}

	term_cols, term_rows := 0, 0
	if state.grid_size_provider != nil && term != nil {
		term_cols, term_rows = state.grid_size_provider(term)
	}

	raw_c := max(1, (ref_w + cw - 1) / cw)
	raw_r := max(1, (ref_h + ch_px - 1) / ch_px)

	if term_cols > 0 && term_rows > 0 && (raw_c > term_cols || raw_r > term_rows) {
		max_w_px := f32(term_cols) * f32(cw)
		max_h_px := f32(max(1, term_rows - 2)) * f32(ch_px)
		scale := min(1.0, min(max_w_px / f32(ref_w), max_h_px / f32(ref_h)))
		fit_w := f32(ref_w) * scale
		fit_h := f32(ref_h) * scale
		cols = max(1, int((fit_w + f32(cw) - 1.0) / f32(cw)))
		rows = max(1, int((fit_h + f32(ch_px) - 1.0) / f32(ch_px)))
		return cols, rows
	}

	return raw_c, raw_r
}

@(private = "file")
_kitty_find_placement_by_uid :: proc(state: ^Kitty_Extension, uid: u64) -> ^Kitty_Placement {
	if uid == 0 do return nil
	for &p in state.placements {
		if p.is_active && p.uid == uid do return &p
	}
	return nil
}

@(private = "file")
_kitty_find_parent_placement :: proc(state: ^Kitty_Extension, parent_img_id, parent_pl_id: u32, screen: Kitty_Screen) -> ^Kitty_Placement {
	parent_img := _kitty_find_image(state, parent_img_id)
	if parent_img == nil || parent_img.id != parent_img_id do return nil
	for &p in state.placements {
		if !p.is_active || p.image_id != parent_img_id || p.screen != screen do continue
		if parent_pl_id == 0 || p.placement_id == parent_pl_id do return &p
	}
	return nil
}

@(private = "file")
_kitty_check_ancestry :: proc(state: ^Kitty_Extension, parent_uid, self_uid: u64) -> Kitty_Error_Code {
	cur_uid := parent_uid
	depth := 1
	for cur_uid != 0 {
		if self_uid != 0 && cur_uid == self_uid do return .Cycle
		if depth > KITTY_MAX_PARENT_DEPTH do return .Too_Deep
		par := _kitty_find_placement_by_uid(state, cur_uid)
		if par == nil do return .No_Parent
		cur_uid = par.parent_uid
		if cur_uid != 0 do depth += 1
	}
	return .None
}

// _kitty_sync_relative_positions resolves x_col/y_row for every active relative
// placement from its root ancestor plus accumulated H/V offsets.
@(private = "file")
_kitty_sync_relative_positions :: proc(state: ^Kitty_Extension) {
	for &p in state.placements {
		if !p.is_active || p.parent_uid == 0 do continue
		dx, dy := p.offset_x, p.offset_y
		cur_uid := p.parent_uid
		root: ^Kitty_Placement = nil
		for _ in 0 ..= KITTY_MAX_PARENT_DEPTH {
			par := _kitty_find_placement_by_uid(state, cur_uid)
			if par == nil do break
			if par.parent_uid == 0 {
				root = par
				break
			}
			dx += par.offset_x
			dy += par.offset_y
			cur_uid = par.parent_uid
		}
		if root != nil {
			p.x_col = root.x_col + dx
			p.y_row = root.y_row + dy
		}
	}
}

// _kitty_prune_orphaned_relatives deactivates any relative placement whose
// parent is gone, and deletes images that lose their last placement this way
// (spec, "Relative placements": parent + descendants form a group).
@(private = "file")
_kitty_prune_orphaned_relatives :: proc(state: ^Kitty_Extension) {
	orphaned_imgs: [MAX_KITTY_IMAGES]bool
	any_pruned := false
	for _ in 0 ..= KITTY_MAX_PARENT_DEPTH {
		changed := false
		for &pl in state.placements {
			if !pl.is_active || pl.parent_uid == 0 do continue
			if _kitty_find_placement_by_uid(state, pl.parent_uid) == nil {
				pl.is_active = false
				changed = true
				any_pruned = true
				for img, i in state.images {
					if img.id == pl.image_id do orphaned_imgs[i] = true
				}
			}
		}
		if !changed do break
	}
	if any_pruned {
		for &img, i in state.images {
			if !orphaned_imgs[i] || img.id == 0 do continue
			_kitty_refresh_active(state, &img)
			if !img.is_active && !img.is_virtual {
				_kitty_delete_image_slot(state, &img)
			}
		}
	}
}

_kitty_handle_put :: proc(state: ^Kitty_Extension, term: rawptr, img_id: u32) -> Kitty_Error_Code {
	if state == nil do return .Invalid_Request
	if state.current_virtual == 1 && state.current_parent_id > 0 {
		return .Invalid_Request
	}
	img := _kitty_find_image(state, img_id)
	if img == nil do return .Not_Found

	if state.current_virtual == 1 {
		if state.current_cols > 0 do img.cols = state.current_cols
		if state.current_rows > 0 do img.rows = state.current_rows
		img.is_virtual = true
		img.is_active = true
		img.gpu_dirty = true
		state.lru_counter += 1
		img.last_used = state.lru_counter
		return .None
	}
	if img.is_virtual do return .None

	target_screen: Kitty_Screen = .Primary
	if state.screen_provider != nil && term != nil {
		target_screen = state.screen_provider(term)
	}

	existing_idx := -1
	free_idx := -1
	for i in 0..<len(state.placements) {
		p := &state.placements[i]
		if state.current_placement > 0 && p.is_active && p.image_id == img.id && p.placement_id == state.current_placement && p.screen == target_screen {
			existing_idx = i
			break
		}
		if free_idx == -1 && !p.is_active do free_idx = i
	}
	existing_uid := state.placements[existing_idx].uid if existing_idx >= 0 else 0

	parent_uid: u64 = 0
	parent_img_id: u32 = 0
	parent_pl_id: u32 = 0
	if state.current_parent_id > 0 {
		parent := _kitty_find_parent_placement(state, state.current_parent_id, state.current_parent_placement, target_screen)
		if parent == nil do return .No_Parent
		if existing_uid != 0 && parent.uid == existing_uid do return .Invalid_Request
		if anc_err := _kitty_check_ancestry(state, parent.uid, existing_uid); anc_err != .None {
			return anc_err
		}
		parent_uid = parent.uid
		parent_img_id = parent.image_id
		parent_pl_id = parent.placement_id
	}

	if state.current_cols > 0 do img.cols = state.current_cols
	if state.current_rows > 0 do img.rows = state.current_rows
	img.is_active = true
	img.gpu_dirty = true
	state.lru_counter += 1
	img.last_used = state.lru_counter

	cols, rows := _kitty_calculate_span(state, img, term)
	cw, ch_px := _kitty_cell_size(state, term)
	cell_x_off := min(max(state.current_offset_x, 0), max(cw - 1, 0))
	cell_y_off := min(max(state.current_offset_y, 0), max(ch_px - 1, 0))

	cur_r, cur_c := 0, 0
	if state.cursor_provider != nil && term != nil && !state.put_at_home {
		cur_r, cur_c = state.cursor_provider(term)
	}

	uid := existing_uid
	if uid == 0 {
		state.next_placement_uid += 1
		uid = state.next_placement_uid
	}

	new_p := Kitty_Placement{
		image_id            = img.id,
		placement_id        = state.current_placement,
		uid                 = uid,
		parent_uid          = parent_uid,
		parent_image_id     = parent_img_id,
		parent_placement_id = parent_pl_id,
		offset_x            = state.current_parent_offset_x if parent_uid != 0 else 0,
		offset_y            = state.current_parent_offset_y if parent_uid != 0 else 0,
		x_col               = cur_c,
		y_row               = cur_r,
		cols                = cols,
		rows                = rows,
		src_x               = state.current_src_x,
		src_y               = state.current_src_y,
		src_w               = state.current_src_w,
		src_h               = state.current_src_h,
		cell_x_offset       = cell_x_off,
		cell_y_offset       = cell_y_off,
		z_index             = state.current_z,
		screen              = target_screen,
		is_active           = true,
	}

	slot_idx := existing_idx if existing_idx >= 0 else free_idx
	if slot_idx >= 0 {
		state.placements[slot_idx] = new_p
	} else {
		slot_idx = len(state.placements)
		append(&state.placements, new_p)
	}

	_kitty_sync_relative_positions(state)

	placed_row := state.placements[slot_idx].y_row
	// Notify grid damage across rows occupied by image so compositor triggers render frame immediately
	if state.damage_notifier != nil && term != nil {
		state.damage_notifier(term, placed_row, rows)
	}

	// Advance cursor according to KGP cursor movement policy (C=0 default: advance, C=1: do not move).
	// Spec: relative placements never move the cursor regardless of C.
	if parent_uid == 0 && state.current_cursor_move == 0 && state.cursor_advancer != nil && term != nil {
		state.cursor_advancer(term, cols, rows)
	}
	return .None
}

// _kitty_handle_clear_screen deactivates the placements of `screen` that an
// erase took away: ED 2 those starting on the screen (y_row >= 0), ED 3 only
// those wholly in the scrollback (a placement still partly on the screen
// stays), and a full reset every one.
_kitty_handle_clear_screen :: proc(state: ^Kitty_Extension, scope: Clear_Scope, screen: Kitty_Screen = .Primary) {
	if state == nil do return
	for i in 0..<len(state.placements) {
		p := &state.placements[i]
		if !p.is_active || p.screen != screen do continue
		switch scope {
		case .Screen:  if p.y_row >= 0 do p.is_active = false
		case .History: if p.y_row + max(p.rows, 1) <= 0 do p.is_active = false
		case .All:     p.is_active = false
		}
	}
	_kitty_prune_orphaned_relatives(state)
}

_kitty_handle_grid_scroll :: proc(state: ^Kitty_Extension, n: int, top, bottom: int, screen: Kitty_Screen = .Primary) {
	if state == nil || n == 0 do return
	for i in 0..<len(state.placements) {
		p := &state.placements[i]
		if !p.is_active || p.screen != screen || p.parent_uid != 0 do continue
		if top == 0 {
			p.y_row -= n
		} else {
			if p.y_row >= top && p.y_row + p.rows <= bottom + 1 {
				p.y_row -= n
			}
		}
	}
	_kitty_sync_relative_positions(state)
}

_kitty_handle_resize :: proc(state: ^Kitty_Extension, new_rows, new_cols: int, delta_y: int, term: rawptr) {
	if state == nil do return
	current_screen: Kitty_Screen = .Primary
	if state.screen_provider != nil && term != nil {
		current_screen = state.screen_provider(term)
	}
	if delta_y != 0 {
		for i in 0..<len(state.placements) {
			p := &state.placements[i]
			if !p.is_active || p.screen != current_screen || p.parent_uid != 0 do continue
			p.y_row += delta_y
		}
	}
	if new_cols > 0 {
		for i in 0..<len(state.placements) {
			p := &state.placements[i]
			if !p.is_active || p.screen != current_screen || p.parent_uid != 0 do continue
			if p.x_col + p.cols > new_cols {
				if p.cols <= new_cols {
					p.x_col = max(0, new_cols - p.cols)
				}
			}
		}
	}
	_kitty_sync_relative_positions(state)
}

_kitty_delete_image_slot :: proc(state: ^Kitty_Extension, img: ^Kitty_Image) {
	if img.borrowed {
		_kitty_unmirror_slot(state, img)
		return
	}
	if len(img.pixels) > 0 {
		_kitty_account_release(state, len(img.pixels))
		delete(img.pixels, state.allocator)
		img.pixels = nil
	}
	_kitty_account_release(state, _kitty_animation_bytes(&img.animation))
	kitty_animation_destroy(&img.animation, state.allocator)
	img.gpu_dirty = true
	img.is_active = false
	img.is_virtual = false
	img.is_indexed = false
	img.last_used = 0
	img.created_seq = 0
	img.image_number = 0
	img.id = 0
}

// _kitty_handle_delete runs a=d (spec, "Deleting images"). Lower case removes
// placements and keeps the image data; upper case also frees an image that
// no placement uses any more. cell_x/cell_y are the 1-based x=/y= keys (an id
// range for d=r). Virtual (Unicode placeholder) placements are only removed
// by d=i/I/r/R/n/N. d=f/F deletes animation frames (frame_num = r=).
_kitty_handle_delete :: proc(
	state: ^Kitty_Extension,
	img_id: u32,
	del_mode: u8,
	p_id: u32,
	cur_col, cur_row, z: int,
	cell_x := 0,
	cell_y := 0,
	img_num: u32 = 0,
	frame_num := 0,
) {
	if state == nil do return
	mode := del_mode if del_mode != 0 else 'a'
	upper := mode >= 'A' && mode <= 'Z'
	touched: [MAX_KITTY_IMAGES]bool

	// Animation frames (d=f/F): deletes 1-based frame r (d=F frees image if no extra frames).
	if mode | 0x20 == 'f' {
		_kitty_handle_delete_frame(state, img_id, img_num, frame_num, free_empty = upper)
		_kitty_prune_orphaned_relatives(state)
		return
	}

	// By image number (d=n/N): acts only on the newest image with number I.
	if mode | 0x20 == 'n' {
		target := _kitty_find_image_by_number(state, img_num)
		if target == nil do return
		for &pl in state.placements {
			if !pl.is_active || pl.image_id != target.id do continue
			if p_id != 0 && pl.placement_id != p_id do continue
			pl.is_active = false
		}
		if p_id != 0 {
			_kitty_prune_orphaned_relatives(state)
			return // one placement only: image and virtual stay
		}
		if upper {
			_kitty_delete_image_slot(state, target)
		} else {
			target.is_virtual = false
			_kitty_refresh_active(state, target)
		}
		_kitty_prune_orphaned_relatives(state)
		return
	}

	// By image id (d=i) or id range (d=r, x ≤ id ≤ y).
	switch mode | 0x20 {
	case 'i', 'r':
		lo, hi := img_id, img_id
		if mode | 0x20 == 'r' do lo, hi = u32(max(cell_x, 0)), u32(max(cell_y, 0))
		if lo == 0 && hi == 0 do return
		for &pl in state.placements {
			if !pl.is_active || pl.image_id < lo || pl.image_id > hi do continue
			if mode | 0x20 == 'i' && p_id != 0 && pl.placement_id != p_id do continue
			pl.is_active = false
		}
		for &img in state.images {
			if img.id == 0 || img.id < lo || img.id > hi do continue
			if mode | 0x20 == 'i' && p_id != 0 do continue // one placement only: image and virtual stay
			if upper {
				_kitty_delete_image_slot(state, &img)
			} else {
				img.is_virtual = false
				_kitty_refresh_active(state, &img)
			}
		}
		_kitty_prune_orphaned_relatives(state)
		return
	}

	for &pl in state.placements {
		if !pl.is_active do continue
		hit := false
		switch mode | 0x20 {
		case 'a': hit = true
		case 'c': hit = _kitty_covers(&pl, cur_col, cur_row)
		case 'p': hit = _kitty_covers(&pl, cell_x - 1, cell_y - 1)
		case 'q': hit = _kitty_covers(&pl, cell_x - 1, cell_y - 1) && pl.z_index == z
		case 'x': hit = cell_x - 1 >= pl.x_col && cell_x - 1 < pl.x_col + pl.cols
		case 'y': hit = cell_y - 1 >= pl.y_row && cell_y - 1 < pl.y_row + pl.rows
		case 'z': hit = pl.z_index == z
		}
		if !hit do continue
		pl.is_active = false
		for img, i in state.images do if img.id == pl.image_id do touched[i] = true
	}
	for &img, i in state.images {
		if !touched[i] || img.id == 0 do continue
		_kitty_refresh_active(state, &img)
		if upper && !img.is_active && !img.is_virtual do _kitty_delete_image_slot(state, &img)
	}
	_kitty_prune_orphaned_relatives(state)
}

// _kitty_free_all frees every image and placement (teardown).
_kitty_free_all :: proc(state: ^Kitty_Extension) {
	for &img in state.images do if img.id != 0 do _kitty_delete_image_slot(state, &img)
	clear(&state.placements)
}

@(private = "file")
_kitty_covers :: proc(pl: ^Kitty_Placement, col, row: int) -> bool {
	return col >= pl.x_col && col < pl.x_col + pl.cols && row >= pl.y_row && row < pl.y_row + pl.rows
}

// _kitty_refresh_active: an image is shown while a placement (or its virtual
// placement) uses it; otherwise it may be evicted.
@(private = "file")
_kitty_refresh_active :: proc(state: ^Kitty_Extension, img: ^Kitty_Image) {
	active := img.is_virtual
	for pl in state.placements do if pl.is_active && pl.image_id == img.id do active = true
	if img.is_active != active do img.gpu_dirty = true
	img.is_active = active
}
