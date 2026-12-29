package term

// Terminal Pane IME Composition (Preedit) & Candidate Window Placement.
// Part of Tier 3 Application Shell (src/app/term/*).
//
// While an OS input method (Japanese, Chinese, Korean, dead keys) is composing
// in a terminal pane:
//   - TEXT_EDITING updates Ime_State and draws the underlined preedit overlay at
//     the focused pane's cursor cell.
//   - KEY_DOWN events during composition (and the commit Return/Space/Tab/Esc
//     keystroke on the same event burst) are swallowed so picking a candidate
//     never executes a half-typed shell command line.
//   - TEXT_INPUT commits the composed UTF-8 string directly to the pane without
//     being dropped by suppress_text_input.
//   - SDL_SetTextInputArea tracks the focused pane's cursor rect so the macOS
//     candidate popup appears next to the cursor.

import "core:time"
import "core:unicode/utf8"
import "vendor:sdl3"
import gui "../../../packages/gui"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"

IME_PREEDIT_MAX :: 256
IME_COMMIT_GUARD_WINDOW :: 30 * time.Millisecond

Ime_State :: struct {
	active:           bool,
	buf:              [IME_PREEDIT_MAX]u8,
	len:              int,
	start:            int, // rune index of selection/clause start (-1 = unset)
	length:           int, // rune count of selection/clause (-1 = unset)
	just_committed:   bool,
	commit_timestamp: u64,
	commit_tick:      time.Tick,
}

ime_text :: proc "contextless" (ime: ^Ime_State) -> string {
	if ime == nil || !ime.active || ime.len <= 0 do return ""
	return string(ime.buf[:ime.len])
}

ime_clear :: proc(ime: ^Ime_State) {
	if ime == nil do return
	ime.active = false
	ime.len = 0
	ime.start = 0
	ime.length = 0
	ime.just_committed = false
}

ime_on_editing :: proc(ime: ^Ime_State, text: string, start, length: i32) -> (changed: bool) {
	if ime == nil do return false
	prev_active := ime.active
	prev_len := ime.len
	prev_start := ime.start
	prev_length := ime.length
	if len(text) == 0 {
		ime.active = false
		ime.len = 0
		ime.start = 0
		ime.length = 0
		return prev_active || prev_len != 0
	}
	n := copy(ime.buf[:], text)
	// Keep valid UTF-8 boundary if truncated.
	for n > 0 && n < len(text) && (ime.buf[n - 1] & 0xC0) == 0x80 {
		n -= 1
	}
	if n > 0 && n < len(text) && ime.buf[n - 1] >= 0xC0 {
		n -= 1
	}
	ime.len = n
	ime.active = n > 0
	ime.start = int(start)
	ime.length = int(length)
	ime.just_committed = false
	return !prev_active || prev_len != n || prev_start != ime.start || prev_length != ime.length || true
}

ime_on_commit :: proc(ime: ^Ime_State, timestamp: u64) -> (was_composing: bool) {
	if ime == nil do return false
	was_composing = ime.active
	ime.active = false
	ime.len = 0
	ime.start = 0
	ime.length = 0
	if was_composing {
		ime.just_committed = true
		ime.commit_timestamp = timestamp
		ime.commit_tick = time.tick_now()
	}
	return was_composing
}

// ime_should_consume_key reports whether ev belongs to the active OS IME
// session (or is the commit Return/Space/Tab/Escape key arriving right after
// TEXT_INPUT on the same burst) and must NOT be sent to the terminal PTY.
ime_should_consume_key :: proc(ime: ^Ime_State, ev: sdl3.KeyboardEvent) -> bool {
	if ime == nil do return false
	if ime.active do return true
	if !ime.just_committed do return false

	within_burst := (ev.timestamp != 0 && ime.commit_timestamp != 0 && ev.timestamp == ime.commit_timestamp) ||
		time.tick_since(ime.commit_tick) <= IME_COMMIT_GUARD_WINDOW
	if !within_burst {
		ime.just_committed = false
		return false
	}

	switch ev.key {
	case sdl3.K_RETURN, sdl3.K_KP_ENTER, sdl3.K_SPACE, sdl3.K_TAB, sdl3.K_ESCAPE:
		ime.just_committed = false
		return true
	}
	ime.just_committed = false
	return false
}

// terminal_cursor_logical_rect returns the focused terminal pane's cursor cell
// rectangle in logical window coordinates (for SDL_SetTextInputArea and preedit
// overlay positioning).
terminal_cursor_logical_rect :: proc(
	layout: ^Layout_State,
	mux: ^mux_feat.Multiplexer,
	density: f32,
) -> (rect: gui.Layout_Rect, ok: bool) {
	if layout == nil || mux == nil do return {}, false
	p := mux_feat.multiplexer_get_focused_pane(mux)
	if p == nil || p.kind != .Terminal || p.session == nil || p.rect[2] <= 0 || p.rect[3] <= 0 do return {}, false

	g, _, parser_ptr := sess_feat.session_pane_parts(p.session, p.surface_id)
	scroll_ptr := sess_feat.session_pane_scroll_offset(p.session, p.surface_id)
	if g == nil || parser_ptr == nil || scroll_ptr == nil do return {}, false

	cur_c := clamp(parser_ptr.cursor.col, 0, max(0, g.col_count - 1))
	cur_r := parser_ptr.cursor.row + scroll_ptr^
	if cur_r < 0 || cur_r >= g.row_count do return {}, false

	eff_px, eff_py := pane_grid_pad(
		p.rect,
		g.row_count,
		g.col_count,
		layout.metrics.cell_w,
		layout.metrics.cell_h,
		layout.metrics.pane_pad_x,
		layout.metrics.pane_pad_y,
	)
	inv := 1.0 / max(f32(1.0), density)
	x := (p.rect[0] + eff_px + f32(cur_c) * layout.metrics.cell_w) * inv
	y := (p.rect[1] + eff_py + f32(cur_r) * layout.metrics.cell_h) * inv
	w := max(f32(1), layout.metrics.cell_w * inv)
	h := max(f32(1), layout.metrics.cell_h * inv)
	return {x = x, y = y, w = w, h = h}, true
}

// gui_ime_preedit_build renders the active terminal IME preedit string at the
// focused pane's cursor position using packages/gui (full CJK/Unicode shaping,
// zero steady-state allocations).
gui_ime_preedit_build :: proc(
	ui: ^gui.Ui,
	ime: ^Ime_State,
	layout: ^Layout_State,
	mux: ^mux_feat.Multiplexer,
	density: f32,
) {
	if ui == nil || ime == nil || !ime.active || ime.len <= 0 do return
	text := ime_text(ime)
	if len(text) == 0 do return
	cur, ok := terminal_cursor_logical_rect(layout, mux, density)
	if !ok do return

	p := term_palette()
	font_sz := max(f32(11), cur.h * 0.72)
	measured := gui.measure_text(ui, text, font_sz)
	pad_x := f32(4)
	box_w := max(cur.w, measured.x + pad_x * 2)
	box_h := max(cur.h, measured.y + 4)

	x := clamp(cur.x, f32(4), max(f32(4), ui.width - box_w - 4))
	y := clamp(cur.y, f32(4), max(f32(4), ui.height - box_h - 4))

	gui.node_open(ui, "term_ime_preedit", {
		position    = .Absolute,
		inset       = {left = gui.px(x), top = gui.px(y)},
		width       = gui.px(box_w),
		height      = gui.px(box_h),
		padding     = {left = gui.px(pad_x), right = gui.px(pad_x)},
		align_items = .Center,
	}, {
		bg           = term_color(p.surface_raised),
		border_color = term_color(p.accent),
		border_width = 1,
		radius       = 4,
		shadow       = term_shadow(p.shadow_sm),
	})

	// Clause underline along the bottom edge of the preedit box.
	gui.node_open(ui, "term_ime_underline", {
		position = .Absolute,
		inset    = {left = gui.px(pad_x), right = gui.px(pad_x), bottom = gui.px(2)},
		height   = gui.px(1.5),
	}, {
		bg = term_color(p.accent),
	})
	gui.node_close(ui)

	// Highlight selected clause if start/length are provided by the IME.
	if ime.start >= 0 && ime.length > 0 {
		s_byte := utf8.rune_offset(text, ime.start)
		e_byte := utf8.rune_offset(text, ime.start + ime.length)
		if s_byte >= 0 {
			if e_byte < 0 do e_byte = len(text)
			if e_byte > s_byte {
				pre_w := gui.measure_text(ui, text[:s_byte], font_sz).x
				sel_w := gui.measure_text(ui, text[s_byte:e_byte], font_sz).x
				if sel_w > 0 {
					gui.node_open(ui, "term_ime_clause", {
						position = .Absolute,
						inset    = {left = gui.px(pad_x + pre_w), top = gui.px(2), bottom = gui.px(2)},
						width    = gui.px(sel_w),
					}, {
						bg     = term_color(p.accent_selection),
						radius = 2,
					})
					gui.node_close(ui)
				}
			}
		}
	}

	gui.node_open(ui, "term_ime_text", {shrink = 0}, {
		text_color = term_color(p.text),
		font_size  = font_sz,
	}, text)
	gui.node_close(ui)

	gui.node_close(ui)
}
