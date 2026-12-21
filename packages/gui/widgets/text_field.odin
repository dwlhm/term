package gui_widgets

// Single-line, left-to-right text field widget built on gui's public node API,
// packages/keymap commands, and packages/text/segment (UAX #29).
//
// Contract notes:
//   - App owns the string buffer (`^[dynamic]u8`), mutated through its own
//     allocator only when text changes. Over `max_len` or allocation failure
//     rejects the edit, reports an error on ui, and leaves the string unchanged.
//   - Requires `Config.text_carets` (no fallback; prescriptive error if nil).
//   - Requires `text_commands_register` on the active keymap (prescriptive
//     error naming `text_commands_register` if missing).
//   - Cut/copy/paste require `Config.clipboard_set` / `Config.clipboard_get`
//     (prescriptive error if nil when invoked).
//   - Undo/redo history lives in gui's fixed extra-state pool (`Config.extra_state_bytes`).
//     On focus loss, undo history is preserved (until the node's state slot is
//     swept after `state_ttl`) while typing coalescing is broken so typing after
//     re-focusing starts a new undo step.
//   - Mouse interaction: single-click places the caret, click-drag selects a
//     range, double-click selects the word under the pointer, and triple-click
//     selects all text in the field.
//   - Blink uses `Config.caret_blink_interval` as a half-period (0 = no blink);
//     schedules `gui.next_wake` at the next toggle while focused and blinking.

import "base:runtime"
import "core:time"
import "core:unicode"
import gui ".."
import keymap "../../keymap"
import segment "../../text/segment"

Text_Field_Options :: struct {
	placeholder:       string,
	max_len:           int, // max UTF-8 byte length; 0 = unlimited
	style:             gui.Style,
	bg:                gui.Color,
	border_color:      gui.Color,
	focus_ring:        gui.Color,
	text_color:        gui.Color,
	placeholder_color: gui.Color,
	selection_color:   gui.Color,
	caret_color:       gui.Color,
	caret_width:       f32,
	font_size:         f32,
	radius:            f32,
}

@(private = "file")
TF_PAD_X :: f32(8)
@(private = "file")
TF_PAD_Y :: f32(6)
@(private = "file")
TF_DEFAULT_CARET_W :: f32(2)
@(private = "file")
TF_DEFAULT_BG :: gui.Color(0x1E1E2EFF)
@(private = "file")
TF_DEFAULT_BORDER :: gui.Color(0x45475AFF)
@(private = "file")
TF_DEFAULT_PLACEHOLDER :: gui.Color(0x6C7086FF)
@(private = "file")
TF_DEFAULT_SELECTION :: gui.Color(0x45475AFF)

@(private = "file")
Text_Field_State :: struct {
	caret:       int,
	anchor:      int,
	scroll_x:    f32,
	blink_start: time.Duration,
	was_focused: bool,
	dragging:    bool,
}

#assert(size_of(Text_Field_State) <= gui.STATE_BYTES)

// ---------------------------------------------------------------------------
// Fixed-capacity Undo/Redo log inside gui.state_extra(ui, n)

@(private = "file")
UNDO_MAGIC :: u32(0x554E444F)

@(private = "file")
Undo_Kind :: enum u8 {
	Other = 0,
	Type  = 1,
}

@(private = "file")
Undo_Header :: struct {
	magic:        u32,
	count:        u32,
	cursor:       u32,
	data_used:    u32,
	can_coalesce: bool,
}

@(private = "file")
Undo_Entry_Head :: struct #packed {
	pos:           u32,
	old_len:       u32,
	new_len:       u32,
	before_caret:  u32,
	before_anchor: u32,
	after_caret:   u32,
	after_anchor:  u32,
	kind:          Undo_Kind,
}

@(private = "file")
undo_init :: proc(extra: []u8) -> (hdr: ^Undo_Header, data: []u8, ok: bool) {
	if len(extra) <= size_of(Undo_Header) + size_of(Undo_Entry_Head) do return nil, nil, false
	hdr = (^Undo_Header)(&extra[0])
	data = extra[size_of(Undo_Header):]
	if hdr.magic != UNDO_MAGIC {
		hdr^ = {magic = UNDO_MAGIC}
	}
	return hdr, data, true
}

@(private = "file")
undo_entry_at :: proc "contextless" (data: []u8, index: u32) -> (off: int, head: Undo_Entry_Head, ok: bool) {
	pos := 0
	for i in u32(0) ..< index + 1 {
		if pos + size_of(Undo_Entry_Head) > len(data) do return 0, {}, false
		h := (^Undo_Entry_Head)(&data[pos])^
		rec_len := size_of(Undo_Entry_Head) + int(h.old_len) + int(h.new_len)
		if pos + rec_len > len(data) do return 0, {}, false
		if i == index do return pos, h, true
		pos += rec_len
	}
	return 0, {}, false
}

@(private = "file")
undo_truncate_redo :: proc "contextless" (hdr: ^Undo_Header, data: []u8) {
	if hdr.cursor >= hdr.count do return
	if hdr.cursor == 0 {
		hdr.count = 0
		hdr.data_used = 0
		return
	}
	off, h, ok := undo_entry_at(data[:hdr.data_used], hdr.cursor - 1)
	if !ok {
		hdr.count = 0
		hdr.cursor = 0
		hdr.data_used = 0
		return
	}
	hdr.data_used = u32(off + size_of(Undo_Entry_Head) + int(h.old_len) + int(h.new_len))
	hdr.count = hdr.cursor
}

@(private = "file")
undo_drop_oldest :: proc "contextless" (hdr: ^Undo_Header, data: []u8) -> bool {
	if hdr.count == 0 do return false
	_, h, ok := undo_entry_at(data[:hdr.data_used], 0)
	if !ok {
		hdr.count = 0
		hdr.cursor = 0
		hdr.data_used = 0
		return false
	}
	first_len := size_of(Undo_Entry_Head) + int(h.old_len) + int(h.new_len)
	rem := int(hdr.data_used) - first_len
	if rem > 0 {
		copy(data[:rem], data[first_len:hdr.data_used])
	}
	hdr.data_used = u32(rem)
	hdr.count -= 1
	if hdr.cursor > 0 do hdr.cursor -= 1
	return true
}

@(private = "file")
undo_break_coalesce :: proc(extra: []u8) {
	hdr, _, ok := undo_init(extra)
	if !ok do return
	hdr.can_coalesce = false
}

@(private = "file")
undo_record :: proc(
	ui: ^gui.Ui,
	extra: []u8,
	pos: int,
	old_bytes: []u8,
	new_bytes: []u8,
	before_caret, before_anchor: int,
	after_caret, after_anchor: int,
	kind: Undo_Kind,
	loc: runtime.Source_Code_Location,
) {
	hdr, data, ok := undo_init(extra)
	if !ok do return

	undo_truncate_redo(hdr, data)

	// Coalesce consecutive typing inserts at the advancing caret.
	if kind == .Type && hdr.can_coalesce && hdr.cursor > 0 && len(old_bytes) == 0 && len(new_bytes) > 0 {
		off, last, found := undo_entry_at(data[:hdr.data_used], hdr.cursor - 1)
		if found && last.kind == .Type && last.old_len == 0 && int(last.pos + last.new_len) == pos {
			need := len(new_bytes)
			if size_of(Undo_Entry_Head) + int(last.new_len) + need <= len(data) {
				dropped := false
				for int(hdr.data_used) + need > len(data) && hdr.count > 1 {
					if !undo_drop_oldest(hdr, data) do break
					dropped = true
				}
				if dropped {
					gui.report_error(
						ui,
						"gui: text field undo history full at %s:%d: oldest step dropped; raise Config.extra_state_bytes",
						loc.file_path,
						loc.line,
					)
					off, last, found = undo_entry_at(data[:hdr.data_used], hdr.cursor - 1)
				}
				if found && int(hdr.data_used) + need <= len(data) {
					copy(data[hdr.data_used:], new_bytes)
					hdr.data_used += u32(need)
					last.new_len += u32(need)
					last.after_caret = u32(after_caret)
					last.after_anchor = u32(after_anchor)
					(^Undo_Entry_Head)(&data[off])^ = last
					return
				}
			}
		}
	}

	need := size_of(Undo_Entry_Head) + len(old_bytes) + len(new_bytes)
	if need > len(data) {
		hdr.count = 0
		hdr.cursor = 0
		hdr.data_used = 0
		hdr.can_coalesce = false
		gui.report_error(
			ui,
			"gui: text field undo step (%d bytes) exceeds history capacity (%d bytes) at %s:%d; raise Config.extra_state_bytes",
			need,
			len(data),
			loc.file_path,
			loc.line,
		)
		return
	}

	dropped := false
	for int(hdr.data_used) + need > len(data) && hdr.count > 0 {
		if !undo_drop_oldest(hdr, data) do break
		dropped = true
	}
	if dropped {
		gui.report_error(
			ui,
			"gui: text field undo history full at %s:%d: oldest step dropped; raise Config.extra_state_bytes",
			loc.file_path,
			loc.line,
		)
	}

	h := Undo_Entry_Head {
		pos           = u32(pos),
		old_len       = u32(len(old_bytes)),
		new_len       = u32(len(new_bytes)),
		before_caret  = u32(before_caret),
		before_anchor = u32(before_anchor),
		after_caret   = u32(after_caret),
		after_anchor  = u32(after_anchor),
		kind          = kind,
	}
	off := int(hdr.data_used)
	(^Undo_Entry_Head)(&data[off])^ = h
	off += size_of(Undo_Entry_Head)
	if len(old_bytes) > 0 {
		copy(data[off:], old_bytes)
		off += len(old_bytes)
	}
	if len(new_bytes) > 0 {
		copy(data[off:], new_bytes)
		off += len(new_bytes)
	}
	hdr.data_used = u32(off)
	hdr.count += 1
	hdr.cursor += 1
	hdr.can_coalesce = (kind == .Type)
}

@(private = "file")
undo_apply :: proc(
	ui: ^gui.Ui,
	buf: ^[dynamic]u8,
	st: ^Text_Field_State,
	extra: []u8,
	max_len: int,
	is_redo: bool,
	loc: runtime.Source_Code_Location,
) -> bool {
	hdr, data, ok := undo_init(extra)
	if !ok do return false
	idx: u32
	if is_redo {
		if hdr.cursor >= hdr.count do return false
		idx = hdr.cursor
	} else {
		if hdr.cursor == 0 do return false
		idx = hdr.cursor - 1
	}
	off, h, found := undo_entry_at(data[:hdr.data_used], idx)
	if !found do return false
	old_slice := data[off + size_of(Undo_Entry_Head):][:h.old_len]
	new_slice := data[off + size_of(Undo_Entry_Head) + int(h.old_len):][:h.new_len]

	pos := int(h.pos)
	if is_redo {
		end := pos + int(h.old_len)
		if pos > len(buf) || end > len(buf) do return false
		if !buf_replace(ui, buf, pos, end, new_slice, max_len, loc) do return false
		hdr.cursor += 1
		st.caret = clamp(int(h.after_caret), 0, len(buf))
		st.anchor = clamp(int(h.after_anchor), 0, len(buf))
	} else {
		end := pos + int(h.new_len)
		if pos > len(buf) || end > len(buf) do return false
		if !buf_replace(ui, buf, pos, end, old_slice, max_len, loc) do return false
		hdr.cursor -= 1
		st.caret = clamp(int(h.before_caret), 0, len(buf))
		st.anchor = clamp(int(h.before_anchor), 0, len(buf))
	}
	hdr.can_coalesce = false
	return true
}

// ---------------------------------------------------------------------------
// Safe buffer editing (app owns ^[dynamic]u8 and its allocator)

@(private = "file")
buf_replace :: proc(
	ui: ^gui.Ui,
	buf: ^[dynamic]u8,
	start, end: int,
	insert: []u8,
	max_len: int,
	loc: runtime.Source_Code_Location,
) -> bool {
	old_len := len(buf)
	del_len := end - start
	ins_len := len(insert)
	new_len := old_len - del_len + ins_len
	if max_len > 0 && new_len > max_len {
		gui.report_error(
			ui,
			"gui: text field edit rejected at %s:%d: %d bytes exceeds max_len %d",
			loc.file_path,
			loc.line,
			new_len,
			max_len,
		)
		return false
	}
	if new_len > cap(buf) {
		if err := reserve(buf, new_len); err != nil {
			gui.report_error(
				ui,
				"gui: text field allocation failed (%v) at %s:%d; text unchanged",
				err,
				loc.file_path,
				loc.line,
			)
			return false
		}
	}
	if ins_len > del_len {
		resize(buf, new_len)
		if end < old_len {
			copy(buf[start + ins_len:], buf[end:old_len])
		}
		if ins_len > 0 {
			copy(buf[start:], insert)
		}
	} else {
		if end < old_len {
			copy(buf[start + ins_len:], buf[end:old_len])
		}
		if ins_len > 0 {
			copy(buf[start:], insert)
		}
		resize(buf, new_len)
	}
	return true
}

@(private = "file")
apply_edit :: proc(
	ui: ^gui.Ui,
	buf: ^[dynamic]u8,
	st: ^Text_Field_State,
	extra: []u8,
	start, end: int,
	insert: []u8,
	max_len: int,
	kind: Undo_Kind,
	loc: runtime.Source_Code_Location,
) -> bool {
	if start == end && len(insert) == 0 do return false
	before_caret := st.caret
	before_anchor := st.anchor

	// Check max_len and capacity BEFORE copying old_bytes into undo history
	// so a rejected edit touches neither buf nor undo history.
	old_len := len(buf)
	del_len := end - start
	ins_len := len(insert)
	new_len := old_len - del_len + ins_len
	if max_len > 0 && new_len > max_len {
		gui.report_error(
			ui,
			"gui: text field edit rejected at %s:%d: %d bytes exceeds max_len %d",
			loc.file_path,
			loc.line,
			new_len,
			max_len,
		)
		return false
	}
	if new_len > cap(buf) {
		if err := reserve(buf, new_len); err != nil {
			gui.report_error(
				ui,
				"gui: text field allocation failed (%v) at %s:%d; text unchanged",
				err,
				loc.file_path,
				loc.line,
			)
			return false
		}
	}

	after_pos := start + ins_len
	undo_record(ui, extra, start, buf[start:end], insert, before_caret, before_anchor, after_pos, after_pos, kind, loc)
	if !buf_replace(ui, buf, start, end, insert, max_len, loc) do return false
	st.caret = after_pos
	st.anchor = after_pos
	return true
}

// ---------------------------------------------------------------------------
// UAX #29 word & grapheme navigation helpers

@(private = "file")
is_whitespace_segment :: proc(s: string) -> bool {
	if len(s) == 0 do return true
	for r in s {
		if !unicode.is_space(r) do return false
	}
	return true
}

@(private = "file")
word_start_left :: proc(s: string, pos: int) -> int {
	p := pos
	for p > 0 {
		prev := segment.word_prev(s, p)
		if !is_whitespace_segment(s[prev:p]) do return prev
		p = prev
	}
	return 0
}

@(private = "file")
word_end_left :: proc(s: string, pos: int) -> int {
	p := pos
	if p == 0 do return 0
	// If inside or at the end of a non-space word, step back past it first.
	prev := segment.word_prev(s, p)
	if !is_whitespace_segment(s[prev:p]) {
		p = prev
	}
	// Skip any preceding whitespace to land at the end of the previous word.
	for p > 0 {
		prev2 := segment.word_prev(s, p)
		if !is_whitespace_segment(s[prev2:p]) do return p
		p = prev2
	}
	return 0
}

@(private = "file")
word_end_right :: proc(s: string, pos: int) -> int {
	p := pos
	for p < len(s) {
		next := segment.word_next(s, p)
		if !is_whitespace_segment(s[p:next]) do return next
		p = next
	}
	return len(s)
}

@(private = "file")
word_start_right :: proc(s: string, pos: int) -> int {
	p := pos
	if p >= len(s) do return len(s)
	next := segment.word_next(s, p)
	if !is_whitespace_segment(s[p:next]) {
		p = next
	}
	for p < len(s) {
		next2 := segment.word_next(s, p)
		if !is_whitespace_segment(s[p:next2]) do return p
		p = next2
	}
	return len(s)
}

@(private = "file")
word_bounds_at :: proc(s: string, pos: int) -> (start, end: int) {
	if len(s) == 0 do return 0, 0
	p := clamp(pos, 0, len(s))
	if p == len(s) {
		start = segment.word_prev(s, p)
		return start, p
	}
	end = segment.word_next(s, p)
	start = segment.word_prev(s, end)
	return start, end
}

// ---------------------------------------------------------------------------
// Caret x-position <-> byte offset conversion (using Config.text_carets)

@(private = "file")
byte_to_caret_x :: proc(s: string, byte_off: int, xs: []f32) -> f32 {
	if len(xs) == 0 do return 0
	target := clamp(byte_off, 0, len(s))
	idx := 0
	pos := 0
	for pos < target && pos < len(s) {
		pos = segment.grapheme_next(s, pos)
		idx += 1
	}
	if idx >= len(xs) do return xs[len(xs) - 1]
	return xs[idx]
}

@(private = "file")
caret_x_to_byte :: proc(s: string, x: f32, xs: []f32) -> int {
	if len(xs) <= 1 || len(s) == 0 do return 0
	if x <= xs[0] do return 0
	last := len(xs) - 1
	if x >= xs[last] do return len(s)
	g_idx := 0
	for i in 0 ..< last {
		if x < xs[i + 1] {
			mid := (xs[i] + xs[i + 1]) * 0.5
			g_idx = i if x < mid else i + 1
			break
		}
	}
	pos := 0
	for _ in 0 ..< g_idx {
		if pos >= len(s) do break
		pos = segment.grapheme_next(s, pos)
	}
	return pos
}

@(private = "file")
snap_to_grapheme :: proc(s: string, off: int) -> int {
	if off <= 0 || len(s) == 0 do return 0
	if off >= len(s) do return len(s)
	pos := 0
	for pos < off {
		next := segment.grapheme_next(s, pos)
		if next > off do return pos
		pos = next
	}
	return pos
}

@(private = "file")
selection_range :: proc "contextless" (st: ^Text_Field_State) -> (lo, hi: int) {
	if st.anchor <= st.caret do return st.anchor, st.caret
	return st.caret, st.anchor
}

// ---------------------------------------------------------------------------
// Public widget: text_field

// text_field is a single-line, left-to-right editable text field.
// The caller owns buf and its allocator. Response includes .Changed on any
// frame where buf's contents changed.
text_field :: proc(
	ui: ^gui.Ui,
	buf: ^[dynamic]u8,
	opts := Text_Field_Options{},
	key: u64 = 0,
	loc := #caller_location,
) -> gui.Response {
	font_size := opts.font_size if opts.font_size > 0 else THEME.font_size
	line_h := font_size * 1.25
	caret_w := opts.caret_width if opts.caret_width > 0 else TF_DEFAULT_CARET_W
	bg := opts.bg if u32(opts.bg) != 0 else TF_DEFAULT_BG
	border_color := opts.border_color if u32(opts.border_color) != 0 else TF_DEFAULT_BORDER
	focus_ring := opts.focus_ring if u32(opts.focus_ring) != 0 else THEME.focus_ring
	text_color := opts.text_color if u32(opts.text_color) != 0 else THEME.text
	placeholder_color := opts.placeholder_color if u32(opts.placeholder_color) != 0 else TF_DEFAULT_PLACEHOLDER
	selection_color := opts.selection_color if u32(opts.selection_color) != 0 else TF_DEFAULT_SELECTION
	caret_color := opts.caret_color if u32(opts.caret_color) != 0 else text_color
	radius := opts.radius if opts.radius > 0 else THEME.radius

	box_style := opts.style
	if box_style.height.unit == .Unset {
		box_style.height = gui.px(line_h + 2 * TF_PAD_Y)
	}
	if box_style.min_width.unit == .Unset && box_style.width.unit == .Unset && box_style.grow == 0 {
		box_style.width = gui.px(200)
	}
	box_style.padding = {
		left   = gui.px(TF_PAD_X),
		right  = gui.px(TF_PAD_X),
		top    = gui.px(TF_PAD_Y),
		bottom = gui.px(TF_PAD_Y),
	}

	n := gui.node_open(ui, "text_field", box_style, {}, key = key, scope = SCOPE_TEXT_FIELD, loc = loc)
	r := gui.response(ui, n)
	if n == gui.NONE {
		gui.node_close(ui)
		return r
	}

	// Contract checks: text_carets callback and registered text commands.
	if !text_commands_registered(gui.node_keymap(ui)) {
		gui.report_contract_error(
			ui,
			"gui: text_field at %s:%d requires text commands in the keymap; call widgets.text_commands_register(km) and include widgets.text_keys(platform) in keymap_build",
			loc.file_path,
			loc.line,
		)
		gui.node_close(ui)
		return r
	}
	if ui.cfg.text_carets == nil {
		// Triggers the prescriptive error (stops in debug, reports in release).
		_, _ = gui.text_carets(ui, "", font_size, loc = loc)
		gui.node_close(ui)
		return r
	}

	st := gui.state(ui, n, Text_Field_State)
	extra := gui.state_extra(ui, n, loc = loc)
	if st == nil {
		gui.node_close(ui)
		return r
	}

	// Clamp caret/anchor in case the app mutated buf externally.
	s_init := string(buf[:])
	st.caret = snap_to_grapheme(s_init, clamp(st.caret, 0, len(s_init)))
	st.anchor = snap_to_grapheme(s_init, clamp(st.anchor, 0, len(s_init)))

	focused := .Focused in r
	now := gui.frame_time(ui)
	if focused && !st.was_focused {
		st.blink_start = now
	} else if !focused && st.was_focused {
		// Preserve undo history across focus loss; break typing coalescing so
		// typing after re-focusing starts a new undo step.
		undo_break_coalesce(extra)
		st.dragging = false
	}
	st.was_focused = focused

	box_rect, has_rect := gui.node_rect(ui, n)
	view_w := max(box_rect.w - 2 * TF_PAD_X, 0) if has_rect else f32(0)
	content_origin_x := box_rect.x + TF_PAD_X if has_rect else f32(0)

	// Measure initial caret x positions for mouse hit-testing.
	carets_x, carets_ok := gui.text_carets(ui, string(buf[:]), font_size, loc = loc)
	if !carets_ok {
		gui.node_close(ui)
		return r
	}

	changed := false
	manual_scroll := false
	interacted := false

	// Mouse click / double-click / drag selection.
	if gui.mouse_pressed(ui) && .Hovered in r && has_rect {
		local_x := gui.mouse_pos(ui).x - content_origin_x + st.scroll_x
		hit_byte := caret_x_to_byte(string(buf[:]), local_x, carets_x)
		clicks := gui.mouse_clicks(ui)
		if clicks >= 3 {
			st.anchor = 0
			st.caret = len(buf)
			st.dragging = false
		} else if clicks == 2 {
			w_lo, w_hi := word_bounds_at(string(buf[:]), hit_byte)
			st.anchor = w_lo
			st.caret = w_hi
			st.dragging = false
		} else {
			st.caret = hit_byte
			st.anchor = hit_byte
			st.dragging = true
		}
		undo_break_coalesce(extra)
		interacted = true
	} else if st.dragging && gui.node_active(ui, n) && has_rect {
		local_x := gui.mouse_pos(ui).x - content_origin_x + st.scroll_x
		hit_byte := caret_x_to_byte(string(buf[:]), local_x, carets_x)
		if hit_byte != st.caret {
			st.caret = hit_byte
			interacted = true
		}
	} else if !gui.mouse_down(ui) {
		st.dragging = false
	}

	// Process keyboard commands and committed text events in input order (L7).
	if focused {
		for ev in gui.node_events(ui, n) {
			switch v in ev {
			case gui.Text_Event:
				if len(v.text) == 0 do continue
				// Single-line field: ignore CR/LF-only text input.
				if v.text == "\r" || v.text == "\n" || v.text == "\r\n" do continue
				lo, hi := selection_range(st)
				kind := Undo_Kind.Type if lo == hi else Undo_Kind.Other
				if apply_edit(ui, buf, st, extra, lo, hi, transmute([]u8)v.text, opts.max_len, kind, loc) {
					changed = true
				}
				interacted = true

			case keymap.Command:
				interacted = true
				s := string(buf[:])
				lo, hi := selection_range(st)
				has_sel := lo != hi

				switch v {
				case TEXT_MOVE_LEFT:
					if has_sel {
						st.caret = lo
					} else {
						st.caret = segment.grapheme_prev(s, st.caret)
					}
					st.anchor = st.caret
					undo_break_coalesce(extra)

				case TEXT_MOVE_RIGHT:
					if has_sel {
						st.caret = hi
					} else {
						st.caret = segment.grapheme_next(s, st.caret)
					}
					st.anchor = st.caret
					undo_break_coalesce(extra)

				case TEXT_MOVE_WORD_START_LEFT:
					st.caret = word_start_left(s, st.caret)
					st.anchor = st.caret
					undo_break_coalesce(extra)

				case TEXT_MOVE_WORD_START_RIGHT:
					st.caret = word_start_right(s, st.caret)
					st.anchor = st.caret
					undo_break_coalesce(extra)

				case TEXT_MOVE_WORD_END_LEFT:
					st.caret = word_end_left(s, st.caret)
					st.anchor = st.caret
					undo_break_coalesce(extra)

				case TEXT_MOVE_WORD_END_RIGHT:
					st.caret = word_end_right(s, st.caret)
					st.anchor = st.caret
					undo_break_coalesce(extra)

				case TEXT_MOVE_LINE_START, TEXT_MOVE_UP:
					st.caret = 0
					st.anchor = 0
					undo_break_coalesce(extra)

				case TEXT_MOVE_LINE_END, TEXT_MOVE_DOWN:
					st.caret = len(s)
					st.anchor = len(s)
					undo_break_coalesce(extra)

				case TEXT_SCROLL_TO_START:
					st.scroll_x = 0
					manual_scroll = true

				case TEXT_SCROLL_TO_END:
					total_w := carets_x[len(carets_x) - 1] if len(carets_x) > 0 else f32(0)
					st.scroll_x = max(total_w + caret_w - view_w, 0)
					manual_scroll = true

				case TEXT_SELECT_LEFT:
					st.caret = segment.grapheme_prev(s, st.caret)
					undo_break_coalesce(extra)

				case TEXT_SELECT_RIGHT:
					st.caret = segment.grapheme_next(s, st.caret)
					undo_break_coalesce(extra)

				case TEXT_SELECT_WORD_START_LEFT:
					st.caret = word_start_left(s, st.caret)
					undo_break_coalesce(extra)

				case TEXT_SELECT_WORD_START_RIGHT:
					st.caret = word_start_right(s, st.caret)
					undo_break_coalesce(extra)

				case TEXT_SELECT_WORD_END_LEFT:
					st.caret = word_end_left(s, st.caret)
					undo_break_coalesce(extra)

				case TEXT_SELECT_WORD_END_RIGHT:
					st.caret = word_end_right(s, st.caret)
					undo_break_coalesce(extra)

				case TEXT_SELECT_LINE_START, TEXT_SELECT_UP:
					st.caret = 0
					undo_break_coalesce(extra)

				case TEXT_SELECT_LINE_END, TEXT_SELECT_DOWN:
					st.caret = len(s)
					undo_break_coalesce(extra)

				case TEXT_SELECT_ALL:
					st.anchor = 0
					st.caret = len(s)
					undo_break_coalesce(extra)

				case TEXT_DELETE_BACK:
					del_lo, del_hi := lo, hi
					if !has_sel {
						del_lo = segment.grapheme_prev(s, st.caret)
						del_hi = st.caret
					}
					if apply_edit(ui, buf, st, extra, del_lo, del_hi, nil, opts.max_len, .Other, loc) {
						changed = true
					}

				case TEXT_DELETE_FORWARD:
					del_lo, del_hi := lo, hi
					if !has_sel {
						del_lo = st.caret
						del_hi = segment.grapheme_next(s, st.caret)
					}
					if apply_edit(ui, buf, st, extra, del_lo, del_hi, nil, opts.max_len, .Other, loc) {
						changed = true
					}

				case TEXT_DELETE_WORD_START_LEFT:
					del_lo, del_hi := lo, hi
					if !has_sel {
						del_lo = word_start_left(s, st.caret)
						del_hi = st.caret
					}
					if apply_edit(ui, buf, st, extra, del_lo, del_hi, nil, opts.max_len, .Other, loc) {
						changed = true
					}

				case TEXT_DELETE_WORD_START_RIGHT:
					del_lo, del_hi := lo, hi
					if !has_sel {
						del_lo = st.caret
						del_hi = word_start_right(s, st.caret)
					}
					if apply_edit(ui, buf, st, extra, del_lo, del_hi, nil, opts.max_len, .Other, loc) {
						changed = true
					}

				case TEXT_DELETE_WORD_END_RIGHT:
					del_lo, del_hi := lo, hi
					if !has_sel {
						del_lo = st.caret
						del_hi = word_end_right(s, st.caret)
					}
					if apply_edit(ui, buf, st, extra, del_lo, del_hi, nil, opts.max_len, .Other, loc) {
						changed = true
					}

				case TEXT_DELETE_TO_LINE_START:
					del_lo, del_hi := lo, hi
					if !has_sel {
						del_lo = 0
						del_hi = st.caret
					}
					if apply_edit(ui, buf, st, extra, del_lo, del_hi, nil, opts.max_len, .Other, loc) {
						changed = true
					}

				case TEXT_DELETE_TO_LINE_END:
					del_lo, del_hi := lo, hi
					if !has_sel {
						del_lo = st.caret
						del_hi = len(s)
					}
					if apply_edit(ui, buf, st, extra, del_lo, del_hi, nil, opts.max_len, .Other, loc) {
						changed = true
					}

				case TEXT_UNDO:
					if undo_apply(ui, buf, st, extra, opts.max_len, false, loc) {
						changed = true
					}

				case TEXT_REDO:
					if undo_apply(ui, buf, st, extra, opts.max_len, true, loc) {
						changed = true
					}

				case TEXT_COPY:
					// Validate clipboard_set callback even if selection is empty.
					if ui.cfg.clipboard_set == nil {
						_ = gui.clipboard_set(ui, "", loc = loc)
					} else if has_sel {
						_ = gui.clipboard_set(ui, s[lo:hi], loc = loc)
					}

				case TEXT_CUT:
					if ui.cfg.clipboard_set == nil {
						_ = gui.clipboard_set(ui, "", loc = loc)
					} else if has_sel {
						if gui.clipboard_set(ui, s[lo:hi], loc = loc) {
							if apply_edit(ui, buf, st, extra, lo, hi, nil, opts.max_len, .Other, loc) {
								changed = true
							}
						}
					}

				case TEXT_PASTE:
					if clip, ok := gui.clipboard_get(ui, loc = loc); ok && len(clip) > 0 {
						if apply_edit(ui, buf, st, extra, lo, hi, transmute([]u8)clip, opts.max_len, .Other, loc) {
							changed = true
						}
					}
				}

			case keymap.Key_Event:
				// Unhandled or IME-preedit raw keys are ignored by text_field;
				// text insertion comes exclusively from Text_Event (input_text).
			}
		}
	}

	if changed {
		r += {.Changed}
	}
	if interacted {
		st.blink_start = now
	}

	// Recompute caret x positions if the string changed this frame.
	s_now := string(buf[:])
	if changed {
		carets_x, carets_ok = gui.text_carets(ui, s_now, font_size, loc = loc)
		if !carets_ok {
			gui.node_close(ui)
			return r
		}
	}

	caret_x := byte_to_caret_x(s_now, st.caret, carets_x)
	total_w := carets_x[len(carets_x) - 1] if len(carets_x) > 0 else f32(0)

	// Measure active IME preedit (only shown when focused).
	preedit_str := ""
	preedit_caret := 0
	preedit_w: f32 = 0
	preedit_caret_x: f32 = 0
	if focused {
		preedit_str, preedit_caret = gui.preedit(ui)
		if len(preedit_str) > 0 {
			if pxs, pok := gui.text_carets(ui, preedit_str, font_size, loc = loc); pok && len(pxs) > 0 {
				preedit_w = pxs[len(pxs) - 1]
				preedit_caret_x = byte_to_caret_x(preedit_str, preedit_caret, pxs)
			}
		}
	}

	// Keep caret visible via horizontal scroll (unless explicit scroll command ran).
	effective_caret_x := caret_x + preedit_caret_x
	effective_total_w := total_w + preedit_w
	if !manual_scroll && view_w > 0 {
		if effective_caret_x < st.scroll_x {
			st.scroll_x = effective_caret_x
		} else if effective_caret_x + caret_w > st.scroll_x + view_w {
			st.scroll_x = effective_caret_x + caret_w - view_w
		}
	}
	if view_w > 0 {
		st.scroll_x = clamp(st.scroll_x, 0, max(effective_total_w + caret_w - view_w, 0))
	} else {
		st.scroll_x = 0
	}

	// Report caret rect in window pixels for SDL_SetTextInputArea.
	if focused && has_rect {
		gui.set_text_input_rect(ui, n, {
			x = content_origin_x + effective_caret_x - st.scroll_x,
			y = box_rect.y + TF_PAD_Y,
			w = caret_w,
			h = line_h,
		})
	}

	// Caret blink visibility: schedule next_wake at the next toggle while focused and blinking.
	blink_interval := gui.caret_blink_interval(ui)
	caret_visible := false
	if focused {
		if blink_interval <= 0 {
			caret_visible = true
		} else {
			if now < st.blink_start do st.blink_start = now
			elapsed := now - st.blink_start
			phase := elapsed / blink_interval
			caret_visible = (phase % 2) == 0
			next_toggle := st.blink_start + (phase + 1) * blink_interval
			gui.request_wake(ui, next_toggle)
		}
	}

	// Set outer box visual (border / focus ring).
	visual := gui.Visual {
		bg           = bg,
		border_color = focus_ring if focused else border_color,
		border_width = 2 if focused else 1,
		radius       = radius,
		cursor       = .Text,
		flags        = {.Hit, .Focusable, .Text_Input, .Reads_Size},
	}
	gui.node_set_visual(ui, n, visual)

	// Inner clipped content box (emits Clip_Push / Clip_Pop around content,
	// selection, preedit underline, and caret).
	clip_style := gui.Style {
		grow     = 1,
		height   = gui.px(line_h),
		overflow = {.Hidden, .Hidden},
	}
	gui.node_open(ui, "text_field_clip", clip_style, {flags = {.Clip}})

	// 1. Selection highlight Rect.
	sel_lo, sel_hi := selection_range(st)
	if focused && sel_lo != sel_hi && len(preedit_str) == 0 {
		sx0 := byte_to_caret_x(s_now, sel_lo, carets_x)
		sx1 := byte_to_caret_x(s_now, sel_hi, carets_x)
		if sx1 > sx0 {
			sel_style := gui.Style {
				position = .Absolute,
				inset    = {left = gui.px(sx0 - st.scroll_x), top = gui.px(0)},
				width    = gui.px(sx1 - sx0),
				height   = gui.px(line_h),
			}
			gui.node_open(ui, "text_field_selection", sel_style, {bg = selection_color})
			gui.node_close(ui)
		}
	}

	// 2. Text content / placeholder / preedit (with underline).
	if len(preedit_str) > 0 {
		prefix := s_now[:st.caret]
		suffix := s_now[st.caret:]
		if len(prefix) > 0 {
			p_style := gui.Style {
				position = .Absolute,
				inset    = {left = gui.px(-st.scroll_x), top = gui.px(0)},
			}
			gui.node_open(ui, "text_field_prefix", p_style, {text_color = text_color, font_size = font_size}, prefix)
			gui.node_close(ui)
		}
		pre_style := gui.Style {
			position = .Absolute,
			inset    = {left = gui.px(caret_x - st.scroll_x), top = gui.px(0)},
		}
		gui.node_open(ui, "text_field_preedit", pre_style, {text_color = text_color, font_size = font_size}, preedit_str)
		gui.node_close(ui)

		if preedit_w > 0 {
			ul_style := gui.Style {
				position = .Absolute,
				inset    = {left = gui.px(caret_x - st.scroll_x), top = gui.px(line_h - 1)},
				width    = gui.px(preedit_w),
				height   = gui.px(1),
			}
			gui.node_open(ui, "text_field_preedit_underline", ul_style, {bg = text_color})
			gui.node_close(ui)
		}
		if len(suffix) > 0 {
			s_style := gui.Style {
				position = .Absolute,
				inset    = {left = gui.px(caret_x + preedit_w - st.scroll_x), top = gui.px(0)},
			}
			gui.node_open(ui, "text_field_suffix", s_style, {text_color = text_color, font_size = font_size}, suffix)
			gui.node_close(ui)
		}
	} else if len(s_now) > 0 {
		t_style := gui.Style {
			position = .Absolute,
			inset    = {left = gui.px(-st.scroll_x), top = gui.px(0)},
		}
		gui.node_open(ui, "text_field_content", t_style, {text_color = text_color, font_size = font_size}, s_now)
		gui.node_close(ui)
	} else if len(opts.placeholder) > 0 {
		ph_style := gui.Style {
			position = .Absolute,
			inset    = {left = gui.px(0), top = gui.px(0)},
		}
		gui.node_open(ui, "text_field_placeholder", ph_style, {text_color = placeholder_color, font_size = font_size}, opts.placeholder)
		gui.node_close(ui)
	}

	// 3. Caret Rect.
	if caret_visible {
		c_style := gui.Style {
			position = .Absolute,
			inset    = {left = gui.px(effective_caret_x - st.scroll_x), top = gui.px(0)},
			width    = gui.px(caret_w),
			height   = gui.px(line_h),
		}
		gui.node_open(ui, "text_field_caret", c_style, {bg = caret_color})
		gui.node_close(ui)
	}

	gui.node_close(ui) // text_field_clip
	gui.node_close(ui) // text_field
	return r
}
