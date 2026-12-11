package terminal_extension

import "base:runtime"
import "core:encoding/base64"
import "core:fmt"
import "core:strings"
import decimal "../../decimal"

MAX_KITTY_IMAGES :: 32

Kitty_Screen :: enum u8 {
	Primary   = 0,
	Alternate = 1,
}

Kitty_Image :: struct {
	id:                 u32,
	image_number:       u32,
	created_seq:        u64,
	width, height:      int,
	channels:           int,
	pixels:             []u8,
	cols, rows:         int,
	x_col, y_row:       int,
	is_virtual:         bool,
	is_indexed:         bool,
	is_active:          bool,
	screen:             Kitty_Screen,
	last_used:          u64,
	gpu_texture:        rawptr,
	gpu_view:           rawptr,
	gpu_group:          rawptr,
	gpu_dirty:          bool,
	animation:          Kitty_Animation,
	// version changes whenever what the image IS changes (pixels transmitted,
	// frames added or replaced), not while its animation plays, and is never
	// reused by another image in the slot: a state-sync core redefines the
	// image for clients only then (D10).
	version:            u64,
	// borrowed: a state-sync viewer mirrored the image (kitty_image_mirror);
	// its frames' pixels (a still image's pixels) are the viewer's, maybe
	// mapped read-only: never freed, counted or written here.
	borrowed:           bool,
}

Kitty_Responder          :: #type proc(term: rawptr, response: []u8) -> bool
Kitty_Cursor_Provider    :: #type proc(term: rawptr) -> (row: int, col: int)
Kitty_Cell_Size_Provider :: #type proc(term: rawptr) -> (cell_w: int, cell_h: int)
Kitty_Grid_Size_Provider :: #type proc(term: rawptr) -> (cols: int, rows: int)
Kitty_Cursor_Advancer    :: #type proc(term: rawptr, cols: int, rows: int)
Kitty_Damage_Notifier    :: #type proc(term: rawptr, start_row, row_count: int)
Kitty_Screen_Provider    :: #type proc(term: rawptr) -> Kitty_Screen
// Sixel_Modes_Provider: DECSDM (?80) set, and ?1070 reset (shared colour registers).
Sixel_Modes_Provider     :: #type proc(term: rawptr) -> (display_mode: bool, shared_colors: bool)

Kitty_Extension :: struct {
	images:              [MAX_KITTY_IMAGES]Kitty_Image,
	pins:                [MAX_KITTY_PINS]Kitty_Pin,
	image_count:         int,
	lru_counter:         u64,
	versions:            u64, // the last Kitty_Image.version handed out
	placements:          [dynamic]Kitty_Placement,
	chunk_buf:           [dynamic]u8,
	in_chunk_transmission: bool,
	current_action:       u8,
	current_id:           u32,
	current_image_number: u32,
	current_placement:    u32,
	current_format:       int, // 8/16 = indexed, 24 = RGB, 32 = RGBA, 100 = PNG
	current_medium:       u8,  // 'd' = direct, 's' = shm, 'f' = file, 't' = temp file
	current_compression:  u8,  // 'z' = zlib / deflate
	current_delete:       u8,  // 'a', 'i', 'n', 'p', 'c', 'q', 'r', 'x', 'y', 'z' (and upper)
	current_cursor_move:  int, // 0 = advance, 1 = keep
	put_at_home:          bool, // place at row 0, col 0 instead of the cursor (sixel DECSDM)
	current_virtual:      int, // 1 = placeholder only (U=1)
	current_shm_size:     int,
	current_file_offset:  int,
	current_width:       int,
	current_height:      int,
	current_cols, current_rows:         int,
	current_src_x, current_src_y:       int,
	current_src_w, current_src_h:       int,
	current_z:                          int,
	current_frame_num, current_gap:     int,
	current_composition:                u8,  // a=f X: 0 alpha blend, 1 overwrite
	current_base_frame:                 int, // a=f c: frame the new frame starts from
	current_edit_frame:                 int, // a=a r: frame whose gap z changes
	current_frame_bg:                   u32, // a=f Y: RGBA for pixels no data covers
	current_anim_state:                 int,
	current_anim_loops:                 int,
	current_offset_x, current_offset_y: int,
	current_parent_id:                  u32,
	current_parent_placement:           u32,
	current_parent_offset_x:            int,
	current_parent_offset_y:            int,
	current_quiet:       int,
	responder:           Kitty_Responder,
	cursor_provider:     Kitty_Cursor_Provider,
	cell_size_provider:  Kitty_Cell_Size_Provider,
	grid_size_provider:  Kitty_Grid_Size_Provider,
	cursor_advancer:     Kitty_Cursor_Advancer,
	damage_notifier:     Kitty_Damage_Notifier,
	screen_provider:     Kitty_Screen_Provider,
	sixel_modes:         Sixel_Modes_Provider,
	// The shared sixel colour registers (?1070 reset): they keep what images
	// define until RIS (sixel_registers_reset).
	sixel_registers:     Sixel_Registers,
	colors:              ^Osc_Color_Config,
	clock:               ^i64, // the Terminal's now_ms (terminal_set_clock); nil = unknown
	media:               ^Media_Loader, // the Terminal's (terminal_set_media_loader); nil = file and shm transfers fail
	session_id:          u32, // names the SHM objects a bound image may read (Terminal.session_id)
	next_anon_id:        u32,
	next_placement_uid:  u64,
	image_seq:           u64,
	total_pixel_bytes:   int,
	allocator:           runtime.Allocator,
}

// Kitty graphics numbers are decimal and 32-bit: unsigned for every key but
// z, signed for z. A malformed one, or one that does not fit, reads as 0;
// it never wraps round to another value (i=4294967338 is not image 42).
_parse_int_val :: proc(s: string) -> int {
	val, ok := decimal.parse_u32(s)
	return int(val) if ok else 0
}

_parse_signed_val :: proc(s: string) -> int {
	val, ok := decimal.parse_i64(s)
	return int(val) if ok && val >= i64(min(i32)) && val <= i64(max(i32)) else 0
}

// A command answers only when it names its image (kitty: `if (g->id ||
// g->image_number)`), and q silences it: q=1 every OK, q=2 every reply
// (kitty: `if (is_ok_response || g->quiet > 1) return NULL`). Both replies
// below go through that gate.

// _kitty_reply_ok answers OK for img_id / current_image_number, naming p when a
// placement was given and r when frame_num > 0 (kitty graphics.c:1164-1169).
_kitty_reply_ok :: proc(state: ^Kitty_Extension, term: rawptr, img_id: u32, extra_keys := "", frame_num := 0) -> bool {
	if state == nil || state.responder == nil || term == nil do return false
	img_num := state.current_image_number
	if (img_id == 0 && img_num == 0) || state.current_quiet >= 1 do return false
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "\x1b_G")
	wrote := false
	if img_id > 0 {
		fmt.sbprintf(&b, "i=%d", img_id)
		wrote = true
	}
	if img_num > 0 {
		fmt.sbprintf(&b, "%sI=%d", "," if wrote else "", img_num)
		wrote = true
	}
	if state.current_placement > 0 {
		fmt.sbprintf(&b, "%sp=%d", "," if wrote else "", state.current_placement)
		wrote = true
	}
	if frame_num > 0 {
		fmt.sbprintf(&b, "%sr=%d", "," if wrote else "", frame_num)
	}
	if len(extra_keys) > 0 {
		strings.write_string(&b, extra_keys)
	}
	strings.write_string(&b, ";OK\x1b\\")
	resp := strings.to_string(b)
	return state.responder(term, transmute([]u8)resp)
}

_kitty_respond_error :: proc(state: ^Kitty_Extension, term: rawptr, img_id: u32, code: Kitty_Error_Code, frame_num := 0) -> bool {
	if state == nil || state.responder == nil || term == nil do return false
	img_num := state.current_image_number
	if (img_id == 0 && img_num == 0) || state.current_quiet >= 2 do return false
	name := kitty_error_name(code)
	if len(name) == 0 do return false
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "\x1b_G")
	wrote := false
	if img_id > 0 {
		fmt.sbprintf(&b, "i=%d", img_id)
		wrote = true
	}
	if img_num > 0 {
		fmt.sbprintf(&b, "%sI=%d", "," if wrote else "", img_num)
		wrote = true
	}
	if state.current_placement > 0 {
		fmt.sbprintf(&b, "%sp=%d", "," if wrote else "", state.current_placement)
		wrote = true
	}
	if frame_num > 0 {
		fmt.sbprintf(&b, "%sr=%d", "," if wrote else "", frame_num)
	}
	fmt.sbprintf(&b, ";%s\x1b\\", name)
	resp := strings.to_string(b)
	return state.responder(term, transmute([]u8)resp)
}

// _kitty_pick_free_id returns the lowest unused image id >= 1 (kitty graphics.c find_free_client_id).
_kitty_pick_free_id :: proc(state: ^Kitty_Extension) -> u32 {
	candidate: u32 = 1
	for {
		used := false
		for i in 0..<MAX_KITTY_IMAGES {
			if state.images[i].id == candidate {
				used = true
				break
			}
		}
		if !used do return candidate
		candidate += 1
	}
}

_kitty_animation_bytes :: proc(anim: ^Kitty_Animation) -> int {
	total := 0
	for frame in anim.frames do total += len(frame.pixels)
	return total
}

_kitty_account_release :: proc(state: ^Kitty_Extension, bytes: int) {
	if bytes > 0 do state.total_pixel_bytes = max(0, state.total_pixel_bytes - bytes)
}

_kitty_account_reserve :: proc(state: ^Kitty_Extension, bytes: int) -> bool {
	if state == nil || bytes <= 0 do return false
	if state.total_pixel_bytes + bytes > KITTY_MAX_TOTAL_PIXEL_BYTES do return false
	state.total_pixel_bytes += bytes
	return true
}

// _kitty_reclaim_pixels evicts idle images (and their placements) until `needed`
// bytes fit into the shared pixel budget.
_kitty_reclaim_pixels :: proc(state: ^Kitty_Extension, needed: int) -> bool {
	if state.total_pixel_bytes + needed <= KITTY_MAX_TOTAL_PIXEL_BYTES do return true
	for i in 0..<MAX_KITTY_IMAGES {
		if state.total_pixel_bytes + needed <= KITTY_MAX_TOTAL_PIXEL_BYTES do return true
		img := &state.images[i]
		if img.id == 0 || img.is_active || img.is_virtual || kitty_is_pinned(state, img.id) do continue
		_kitty_handle_delete(state, img.id, 'I', 0, 0, 0, 0)
	}
	return state.total_pixel_bytes + needed <= KITTY_MAX_TOTAL_PIXEL_BYTES
}

@(private = "file")
_kitty_find_lru_slot :: proc(state: ^Kitty_Extension) -> int {
	oldest_lru: u64 = max(u64)
	slot := -1
	for i in 0..<MAX_KITTY_IMAGES {
		img := &state.images[i]
		if !img.is_active && !kitty_is_pinned(state, img.id) && img.last_used < oldest_lru {
			oldest_lru = img.last_used
			slot = i
		}
	}
	if slot != -1 do return slot

	oldest_lru = max(u64)
	for i in 0..<MAX_KITTY_IMAGES {
		img := &state.images[i]
		if !kitty_is_pinned(state, img.id) && img.last_used < oldest_lru {
			oldest_lru = img.last_used
			slot = i
		}
	}
	return slot
}

_kitty_store_image :: proc(state: ^Kitty_Extension, img_id: u32, w, h: int, px: []u8, term: rawptr, place: bool) -> (bool, Kitty_Error_Code) {
	if state == nil do return false, .Invalid_Request
	if !kitty_dims_valid(w, h) do return false, .Invalid_Request
	if len(px) < w * h * 4 do return false, .Invalid_Request
	if !_kitty_reclaim_pixels(state, len(px)) do return false, .Out_Of_Space
	if !_kitty_account_reserve(state, len(px)) do return false, .Out_Of_Space

	slot := -1
	for i in 0..<MAX_KITTY_IMAGES {
		img := &state.images[i]
		if img_id > 0 && img.id == img_id {
			slot = i
			break
		}
		if slot == -1 && img.id == 0 && !img.is_active {
			slot = i
		}
	}
	if slot == -1 do slot = _kitty_find_lru_slot(state)
	if slot == -1 {
		_kitty_account_release(state, len(px))
		return false, .Out_Of_Space
	}

	target := &state.images[slot]
	if target.id != 0 do _kitty_handle_delete(state, target.id, 'I', 0, 0, 0, 0)
	target = &state.images[slot]
	target.id, target.width, target.height, target.channels, target.pixels = img_id, w, h, 4, px
	target.image_number = state.current_image_number
	state.image_seq += 1
	target.created_seq = state.image_seq
	target.is_indexed = (state.current_format == 8 || state.current_format == 16)
	_kitty_bump(state, target)
	target.screen = state.screen_provider(term) if (state.screen_provider != nil && term != nil) else .Primary
	target.is_virtual = (!place && state.current_virtual == 1)
	target.gpu_dirty = true
	target.is_active = place || target.is_virtual
	target.cols = state.current_cols
	target.rows = state.current_rows
	state.lru_counter += 1
	target.last_used = state.lru_counter

	if place {
		put_err := _kitty_handle_put(state, term, img_id)
		if put_err != .None {
			target.is_active = target.is_virtual
			return false, put_err
		}
	}
	return true, .None
}

_kitty_reset_ctrl_state :: proc(state: ^Kitty_Extension) {
	if state == nil do return
	state.current_cols, state.current_rows, state.current_width, state.current_height = 0, 0, 0, 0
	state.current_src_x, state.current_src_y, state.current_src_w, state.current_src_h = 0, 0, 0, 0
	state.current_z, state.current_frame_num, state.current_gap = 0, 0, 0
	state.current_composition = 0
	state.current_base_frame, state.current_edit_frame, state.current_frame_bg = 0, 0, 0
	state.current_anim_state, state.current_anim_loops = 0, 0
	state.current_offset_x, state.current_offset_y = 0, 0
	state.current_parent_id, state.current_parent_placement = 0, 0
	state.current_parent_offset_x, state.current_parent_offset_y = 0, 0
	state.current_medium, state.current_format, state.current_delete = 'd', 32, 0
	state.current_compression = 0
	state.current_virtual, state.current_cursor_move, state.current_quiet, state.current_shm_size = 0, 0, 0, 0
	state.current_file_offset = 0
	state.current_action = 't' // the spec's default for a
	state.current_id = 0
	state.current_image_number = 0
	state.current_placement = 0
	state.in_chunk_transmission = false
}

_kitty_sanitize_base64 :: proc(raw: []u8, allocator: runtime.Allocator) -> []u8 {
	if len(raw) == 0 do return nil
	clean := make([dynamic]u8, 0, len(raw), allocator)
	for b in raw {
		switch b {
		case '\r', '\n', ' ', '\t':
			continue
		case '-':
			append(&clean, '+') // Base64URL translation
		case '_':
			append(&clean, '/') // Base64URL translation
		case 'A'..='Z', 'a'..='z', '0'..='9', '+', '/':
			append(&clean, b)
		case '=':
			// Discard intermediate '=' padding; we re-pad correctly at the end
			continue
		case:
			continue
		}
	}
	rem := len(clean) % 4
	if rem == 1 {
		// One character holds 6 of a byte's 8 bits: no decoder gets a byte
		// out of it (kitty's base64_decode8 drops it too), so the payload
		// just decodes shorter and the load answers that.
		pop(&clean)
	} else if rem == 2 {
		append(&clean, '=')
		append(&clean, '=')
	} else if rem == 3 {
		append(&clean, '=')
	}
	return clean[:]
}

// _kitty_decode_chunk_buf decodes the transfer: px is non-nil exactly when err
// is .None, and err is the answer for a transfer that did not decode.
// The payload's base64 is never an error by itself (kitty base64.h
// base64_decode8 ignores the decoder's result): no payload, or one with no
// valid group, is simply no data, and the load answers why that is not an
// image (ENODATA, EBADF, EBADPNG, EINVAL).
// _kitty_decode_raw_b64 decodes base64 payload bytes without touching state.chunk_buf.
_kitty_decode_raw_b64 :: proc(state: ^Kitty_Extension, raw: []u8) -> (px: []u8, w, h: int, err: Kitty_Error_Code) {
	clean_buf := _kitty_sanitize_base64(raw, state.allocator)
	defer delete(clean_buf, state.allocator)

	// clean_buf holds only alphabet characters in whole, padded groups, so
	// decoding can fail only to allocate.
	decoded, dec_err := base64.decode(string(clean_buf), allocator = state.allocator)
	if dec_err != nil do return nil, 0, 0, .Out_Of_Memory
	defer delete(decoded, state.allocator)

	return _kitty_decode_payload(state, decoded)
}

_kitty_decode_chunk_buf :: proc(state: ^Kitty_Extension) -> (px: []u8, w, h: int, err: Kitty_Error_Code) {
	defer clear(&state.chunk_buf)
	return _kitty_decode_raw_b64(state, state.chunk_buf[:])
}

// _kitty_finish_transmission stores the transmitted image; ok = it was stored
// (only then may the caller answer OK). Failures answer their own error.
_kitty_finish_transmission :: proc(state: ^Kitty_Extension, term: rawptr, place: bool) -> (ok: bool, assigned_id: u32) {
	px, w, h, err := _kitty_decode_chunk_buf(state)
	if err != .None {
		_kitty_respond_error(state, term, state.current_id, err)
		return false, 0
	}

	if !kitty_dims_valid(w, h) || len(px) < w * h * 4 {
		delete(px, state.allocator)
		_kitty_respond_error(state, term, state.current_id, .Invalid_Request)
		return false, 0
	}

	img_id := state.current_id
	if img_id == 0 {
		if state.current_image_number > 0 {
			img_id = _kitty_pick_free_id(state)
		} else {
			state.next_anon_id += 1
			img_id = 0x80000000 + state.next_anon_id
		}
	}
	// Ownership of `px` transfers to the image store when stored (even if a=T's put subsequently fails).
	stored, store_err := _kitty_store_image(state, img_id, w, h, px, term, place)
	if !stored {
		if store_err == .Out_Of_Space || store_err == .Invalid_Request && _kitty_find_image(state, img_id) == nil {
			delete(px, state.allocator)
		}
		reply_id := img_id if (state.current_id > 0 || state.current_image_number > 0) else state.current_id
		_kitty_respond_error(state, term, reply_id, store_err)
		return false, 0
	}
	return true, img_id if (state.current_id > 0 || state.current_image_number > 0) else 0
}

_kitty_finish_frame_transmission :: proc(state: ^Kitty_Extension, term: rawptr, img_id: u32) -> (ok: bool, resolved_id: u32, resolved_frame: int) {
	if img_id == 0 && state.current_image_number == 0 {
		clear(&state.chunk_buf)
		return false, 0, 0
	}
	img := _kitty_find_image(state, img_id) if img_id > 0 else _kitty_find_image_by_number(state, state.current_image_number)
	if img == nil {
		clear(&state.chunk_buf)
		_kitty_respond_error(state, term, img_id, .Not_Found, frame_num = state.current_frame_num)
		return false, 0, 0
	}
	if img.is_indexed || state.current_format == 8 || state.current_format == 16 {
		clear(&state.chunk_buf)
		_kitty_respond_error(state, term, img.id, .Invalid_Request, frame_num = state.current_frame_num)
		return false, 0, 0
	}

	// kitty graphics.c:2089-2092: resolve frame_number before load/decode so all
	// subsequent OK and error replies carry r=<resolved>.
	next_frame := max(1, len(img.animation.frames)) + 1
	resolved := state.current_frame_num
	if resolved <= 0 || resolved > next_frame {
		resolved = next_frame
	}

	px, w, h, err := _kitty_decode_chunk_buf(state)
	if err != .None {
		_kitty_respond_error(state, term, img.id, err, frame_num = resolved)
		return false, 0, 0
	}

	if !kitty_dims_valid(w, h) || len(px) < w * h * 4 {
		delete(px, state.allocator)
		_kitty_respond_error(state, term, img.id, .Invalid_Request, frame_num = resolved)
		return false, 0, 0
	}
	return _kitty_handle_frame(state, term, img, px, w, h, resolved), img.id, resolved
}

// _kitty_handle_feature_query handles a=q with e=<action> without mutating
// state.current_* or state.chunk_buf so an in-progress chunked upload is
// unaffected (spec: "Querying support for protocol features", kitty graphics.c:1050-1146).
_kitty_handle_feature_query :: proc(state: ^Kitty_Extension, ctrl_str: string, term: rawptr) -> bool {
	act: u8 = 0
	feat: u8 = 0
	qid: u32 = 0
	qnum: u32 = 0
	quiet: int = 0
	scan := ctrl_str
	for part in strings.split_iterator(&scan, ",") {
		eq := strings.index_byte(part, '=')
		if eq < 1 do continue
		k, v := part[0], part[eq + 1:]
		switch k {
		case 'a': if len(v) > 0 do act = v[0]
		case 'e': if len(v) > 0 do feat = v[0]
		case 'i': qid = u32(_parse_int_val(v))
		case 'I': qnum = u32(_parse_int_val(v))
		case 'q': quiet = _parse_int_val(v)
		}
	}
	if act != 'q' || feat == 0 do return false

	if qid > 0 && qnum > 0 {
		if state.responder != nil && term != nil && quiet < 2 {
			resp := fmt.tprintf("\x1b_Gi=%d,I=%d;EINVAL\x1b\\", qid, qnum)
			state.responder(term, transmute([]u8)resp)
		}
		return true
	}
	if qid == 0 do return true
	if state.responder == nil || term == nil || quiet >= 1 do return true

	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "\x1b_Gi=%d", qid)

	// Actions Term supports: t, T, q, p, d, f, a, c.
	supported_action := false
	switch feat {
	case 't', 'T', 'q', 'p', 'd', 'f', 'a', 'c': supported_action = true
	}
	if supported_action {
		fmt.sbprintf(&b, ",e=%c", feat)
		it := ctrl_str
		for part in strings.split_iterator(&it, ",") {
			eq := strings.index_byte(part, '=')
			if eq < 1 do continue
			k, v := part[0], part[eq + 1:]
			// a, i, I, m, q, e are never echoed as feature keys.
			if k == 'a' || k == 'i' || k == 'I' || k == 'm' || k == 'q' || k == 'e' do continue
			switch feat {
			case 't', 'T', 'q', 'f':
				switch k {
				case 't':
					if len(v) > 0 && (v[0] == 'd' || v[0] == 'f' || v[0] == 't' || v[0] == 's') {
						fmt.sbprintf(&b, ",t=%c", v[0])
					}
				case 'o':
					if len(v) > 0 && v[0] == 'z' do strings.write_string(&b, ",o=z")
				case 'f':
					fv := _parse_int_val(v)
					if fv == 24 || fv == 32 || fv == 100 || (feat != 'f' && (fv == 8 || fv == 16)) {
						fmt.sbprintf(&b, ",f=%d", fv)
					}
				case 's', 'v':
					iv := _parse_int_val(v)
					if iv > 0 && iv <= KITTY_MAX_DIMENSION do fmt.sbprintf(&b, ",%c=%d", k, iv)
				case 'S', 'O':
					iv := _parse_int_val(v)
					if iv > 0 do fmt.sbprintf(&b, ",%c=%d", k, iv)
				case 'x', 'y', 'c', 'r':
					if feat == 'f' || feat == 'T' {
						iv := _parse_int_val(v)
						if iv > 0 do fmt.sbprintf(&b, ",%c=%d", k, iv)
					}
				case 'z':
					if feat == 'f' || feat == 'T' {
						sv := _parse_signed_val(v)
						if sv != 0 do fmt.sbprintf(&b, ",z=%d", sv)
					}
				case 'X':
					if feat == 'f' {
						if _parse_int_val(v) == 1 do strings.write_string(&b, ",X=1")
					} else if feat == 'T' {
						iv := _parse_int_val(v)
						if iv > 0 do fmt.sbprintf(&b, ",X=%d", iv)
					}
				case 'Y':
					if feat == 'f' || feat == 'T' {
						iv := _parse_int_val(v)
						if iv > 0 do fmt.sbprintf(&b, ",Y=%d", iv)
					}
				case 'p', 'w', 'h', 'P', 'Q':
					if feat == 'T' {
						iv := _parse_int_val(v)
						if iv > 0 do fmt.sbprintf(&b, ",%c=%d", k, iv)
					}
				case 'H', 'V':
					if feat == 'T' {
						sv := _parse_signed_val(v)
						if sv != 0 do fmt.sbprintf(&b, ",%c=%d", k, sv)
					}
				case 'C', 'U':
					if feat == 'T' && _parse_int_val(v) == 1 do fmt.sbprintf(&b, ",%c=1", k)
				}
			case 'p':
				switch k {
				case 'p', 'x', 'y', 'w', 'h', 'c', 'r', 'X', 'Y', 'P', 'Q':
					iv := _parse_int_val(v)
					if iv > 0 do fmt.sbprintf(&b, ",%c=%d", k, iv)
				case 'C', 'U':
					if _parse_int_val(v) == 1 do fmt.sbprintf(&b, ",%c=1", k)
				case 'z', 'H', 'V':
					sv := _parse_signed_val(v)
					if sv != 0 do fmt.sbprintf(&b, ",%c=%d", k, sv)
				}
			case 'd':
				switch k {
				case 'd':
					if len(v) > 0 {
						switch v[0] | 0x20 {
						case 'a', 'i', 'n', 'c', 'f', 'p', 'q', 'r', 'x', 'y', 'z':
							fmt.sbprintf(&b, ",d=%c", v[0])
						}
					}
				case 'p', 'x', 'y':
					iv := _parse_int_val(v)
					if iv > 0 do fmt.sbprintf(&b, ",%c=%d", k, iv)
				case 'z':
					sv := _parse_signed_val(v)
					if sv != 0 do fmt.sbprintf(&b, ",z=%d", sv)
				}
			case 'a':
				switch k {
				case 's':
					iv := _parse_int_val(v)
					if iv >= 1 && iv <= 3 do fmt.sbprintf(&b, ",s=%d", iv)
				case 'v', 'r', 'c':
					iv := _parse_int_val(v)
					if iv > 0 do fmt.sbprintf(&b, ",%c=%d", k, iv)
				case 'z':
					sv := _parse_signed_val(v)
					if sv != 0 do fmt.sbprintf(&b, ",z=%d", sv)
				}
			case 'c':
				switch k {
				case 'r', 'c', 'x', 'y', 'w', 'h', 'X', 'Y':
					iv := _parse_int_val(v)
					if iv > 0 do fmt.sbprintf(&b, ",%c=%d", k, iv)
				case 'C':
					if _parse_int_val(v) == 1 do strings.write_string(&b, ",C=1")
				}
			}
		}
	}
	strings.write_string(&b, ";OK\x1b\\")
	resp := strings.to_string(b)
	state.responder(term, transmute([]u8)resp)
	return true
}

kitty_graphics_handle_apc :: proc(ext: ^Terminal_Extension, payload: []u8, term: rawptr) -> bool {
	if ext == nil || len(payload) < 2 || payload[0] != 'G' do return false
	state := (^Kitty_Extension)(ext.user_data)
	if state == nil do return false

	semi_idx := -1
	for i in 1..<len(payload) {
		if payload[i] == ';' { semi_idx = i; break }
	}

	ctrl_str := string(payload[1:semi_idx]) if semi_idx >= 0 else string(payload[1:])
	if _kitty_handle_feature_query(state, ctrl_str, term) do return true

	action, more := _kitty_parse_ctrl_params(state, ctrl_str)
	img_id := state.current_id

	// Spec: "Specifying both i and I keys in any command is an error. The
	// terminal must reply with an EINVAL error message, unless silenced."
	if state.current_id > 0 && state.current_image_number > 0 {
		_kitty_respond_error(state, term, state.current_id, .Invalid_Request)
		if !state.in_chunk_transmission do _kitty_reset_ctrl_state(state)
		return true
	}

	switch action {
	case 'q':
		if img_id > 0 {
			raw_b64 := payload[semi_idx + 1:] if (semi_idx >= 0 && semi_idx + 1 < len(payload)) else nil
			px, _, _, err := _kitty_decode_raw_b64(state, raw_b64)
			if err != .None {
				_kitty_respond_error(state, term, img_id, err)
			} else {
				delete(px, state.allocator)
				_kitty_reply_ok(state, term, img_id)
			}
		}
		_kitty_reset_ctrl_state(state)
		return true
	case 'd':
		cur_c, cur_r := 0, 0
		if state.cursor_provider != nil && term != nil {
			cur_r, cur_c = state.cursor_provider(term)
		}
		_kitty_handle_delete(
			state,
			img_id,
			state.current_delete,
			state.current_placement,
			cur_c,
			cur_r,
			state.current_z,
			cell_x = state.current_src_x,
			cell_y = state.current_src_y,
			img_num = state.current_image_number,
			frame_num = state.current_frame_num,
		)
		// No reply, OK or error: kitty's grman_handle_command leaves ret NULL
		// for a=d (kitty/graphics.c:3120,3214).
		_kitty_reset_ctrl_state(state)
		return true
	case 'p':
		if img_id > 0 || state.current_image_number > 0 {
			img := _kitty_find_image(state, img_id) if img_id > 0 else _kitty_find_image_by_number(state, state.current_image_number)
			if img == nil {
				_kitty_respond_error(state, term, img_id, .Not_Found)
			} else {
				err := _kitty_handle_put(state, term, img.id)
				if err != .None {
					_kitty_respond_error(state, term, img.id, err)
				} else {
					_kitty_reply_ok(state, term, img.id)
				}
			}
		}
		_kitty_reset_ctrl_state(state)
		return true
	case 'f':
		if semi_idx >= 0 && semi_idx + 1 < len(payload) {
			append(&state.chunk_buf, ..payload[semi_idx + 1:])
		}
		state.in_chunk_transmission = (more != 0)
		if more == 0 {
			finish_id := state.current_id
			stored, resolved_id, resolved_frame := _kitty_finish_frame_transmission(state, term, finish_id)
			if stored do _kitty_reply_ok(state, term, resolved_id, frame_num = resolved_frame)
			_kitty_reset_ctrl_state(state)
		}
		return true
	case 'a':
		if img_id > 0 || state.current_image_number > 0 {
			img := _kitty_find_image(state, img_id) if img_id > 0 else _kitty_find_image_by_number(state, state.current_image_number)
			if img == nil {
				_kitty_respond_error(state, term, img_id, .Not_Found, frame_num = state.current_edit_frame)
			} else {
				_kitty_handle_anim_ctrl(state, img)
			}
		}
		_kitty_reset_ctrl_state(state)
		return true
	case 'c':
		if img_id > 0 || state.current_image_number > 0 {
			img := _kitty_find_image(state, img_id) if img_id > 0 else _kitty_find_image_by_number(state, state.current_image_number)
			if img == nil {
				_kitty_respond_error(state, term, img_id, .Not_Found)
			} else {
				err := _kitty_handle_compose(state, img)
				if err != .None {
					_kitty_respond_error(state, term, img.id, err)
				} else {
					_kitty_reply_ok(state, term, img.id)
				}
			}
		}
		_kitty_reset_ctrl_state(state)
		return true
	case 't', 'T':
		if semi_idx >= 0 && semi_idx + 1 < len(payload) {
			append(&state.chunk_buf, ..payload[semi_idx + 1:])
		}
		state.in_chunk_transmission = (more != 0)
		if more == 0 {
			stored, assigned_id := _kitty_finish_transmission(state, term, place = (action == 'T'))
			if stored do _kitty_reply_ok(state, term, assigned_id)
			_kitty_reset_ctrl_state(state)
		}
		return true
	}
	return false
}

kitty_graphics_init :: proc(ext: ^Terminal_Extension, term: rawptr) {
	if ext == nil do return
	state := new(Kitty_Extension, context.allocator)
	state.allocator = context.allocator
	state.chunk_buf = make([dynamic]u8, 0, 16384, state.allocator)
	state.placements = make([dynamic]Kitty_Placement, 0, 256, state.allocator)
	_kitty_reset_ctrl_state(state)
	sixel_registers_reset(&state.sixel_registers)
	ext.user_data = rawptr(state)
}

kitty_graphics_deinit :: proc(ext: ^Terminal_Extension) {
	if ext == nil || ext.user_data == nil do return
	state := (^Kitty_Extension)(ext.user_data)
	_kitty_free_all(state)
	delete(state.chunk_buf)
	delete(state.placements)
	free(state, state.allocator)
	ext.user_data = nil
}

kitty_graphics_handle_clear :: proc(ext: ^Terminal_Extension, scope: Clear_Scope, term: rawptr) {
	if ext == nil || ext.user_data == nil do return
	state := (^Kitty_Extension)(ext.user_data)
	screen: Kitty_Screen = .Primary
	if state.screen_provider != nil && term != nil {
		screen = state.screen_provider(term)
	}
	_kitty_handle_clear_screen(state, scope, screen)
}

kitty_graphics_handle_scroll :: proc(ext: ^Terminal_Extension, n: int, top, bottom: int, term: rawptr) {
	if ext == nil || ext.user_data == nil do return
	state := (^Kitty_Extension)(ext.user_data)
	if len(state.placements) == 0 do return // every LF scrolls: skip the screen lookup when nothing is placed
	screen: Kitty_Screen = .Primary
	if state.screen_provider != nil && term != nil {
		screen = state.screen_provider(term)
	}
	_kitty_handle_grid_scroll(state, n, top, bottom, screen)
}

kitty_graphics_handle_resize :: proc(ext: ^Terminal_Extension, new_rows, new_cols: int, delta_y: int, term: rawptr) {
	if ext == nil || ext.user_data == nil do return
	state := (^Kitty_Extension)(ext.user_data)
	_kitty_handle_resize(state, new_rows, new_cols, delta_y, term)
}

kitty_graphics_handle_dcs :: proc(ext: ^Terminal_Extension, payload: []u8, term: rawptr) -> bool {
	if ext == nil || ext.user_data == nil || len(payload) == 0 do return false
	state := (^Kitty_Extension)(ext.user_data)

	q_found := false
	for b in payload {
		if b == 'q' || b == 'Q' {
			q_found = true
			break
		}
		if (b < '0' || b > '9') && b != ';' && b != '?' && b != ' ' {
			return false
		}
	}
	if !q_found do return false

	display_mode, shared_colors := false, false
	if state.sixel_modes != nil && term != nil do display_mode, shared_colors = state.sixel_modes(term)

	// ?1070 set (the default): each image starts from the default registers
	// (xterm graphics.c init_graphic).
	private_registers: Sixel_Registers
	registers := &state.sixel_registers
	if !shared_colors {
		sixel_registers_reset(&private_registers)
		registers = &private_registers
	}
	px, w, h, ok := sixel_decode(payload, registers, state.allocator)
	if !ok || len(px) == 0 || w <= 0 || h <= 0 do return false

	state.next_anon_id += 1
	img_id := 0x82000000 + state.next_anon_id

	// DECSDM set, no sixel scrolling (xterm graphics_sixel.c): the image goes
	// to the top-left of the screen and the cursor stays where it is.
	// The control state may belong to a kitty transmission still in chunks.
	saved_move := state.current_cursor_move
	state.put_at_home, state.current_cursor_move = display_mode, 1 if display_mode else 0
	_, _ = _kitty_store_image(state, img_id, w, h, px, term, place = true)
	state.put_at_home, state.current_cursor_move = false, saved_move
	return true
}

// KITTY_EXTENSION_NAME: the name the kitty graphics extension registers under.
KITTY_EXTENSION_NAME :: "kitty_graphics"

kitty_graphics_extension_make :: proc(allocator := context.allocator) -> Terminal_Extension {
	return Terminal_Extension{
		name          = KITTY_EXTENSION_NAME,
		user_data     = nil,
		init          = kitty_graphics_init,
		handle_apc    = kitty_graphics_handle_apc,
		handle_dcs    = kitty_graphics_handle_dcs,
		handle_clear  = kitty_graphics_handle_clear,
		handle_scroll = kitty_graphics_handle_scroll,
		handle_resize = kitty_graphics_handle_resize,
		deinit        = kitty_graphics_deinit,
	}
}

kitty_graphics_get_image :: proc(ext_ptr: rawptr, id: u32) -> ^Kitty_Image {
	if ext_ptr == nil do return nil
	return _kitty_find_image((^Kitty_Extension)(ext_ptr), id)
}

// _kitty_bump marks img as redefined (Kitty_Image.version).
_kitty_bump :: proc(state: ^Kitty_Extension, img: ^Kitty_Image) {
	state.versions += 1
	img.version = state.versions
}
