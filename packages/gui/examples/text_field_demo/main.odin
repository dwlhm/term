package text_field_demo

// Real SDL3 window demo for packages/gui's K3 single-line text field:
// real IME (SDL_StartTextInput/StopTextInput/SetTextInputArea, TEXT_EDITING,
// TEXT_INPUT), real system clipboard, real caret blink, HiDPI text through
// packages/text/core (shaping, OS font fallback, color emoji; font.odin), and
// F1 grapheme boundary tick overlay.

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:hash"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import "vendor:sdl3"
import gui "../.."
import w "../../widgets"
import keymap "../../../keymap"
import linebreak "../../../text/linebreak"
import segment "../../../text/segment"

// The base face. macOS: the system UI font, San Francisco: CoreText's
// CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, ...) font has
// kCTFontURLAttribute file:///System/Library/Fonts/SFNS.ttf on macOS 27.2.
// It has no CJK, Arabic or emoji glyphs; fallback_system finds those.
// Other OSes have no fixed path for a UI font: pass --font.
when ODIN_OS == .Darwin {
	DEFAULT_FONT :: "/System/Library/Fonts/SFNS.ttf"
} else {
	DEFAULT_FONT :: ""
}
DEFAULT_WIN_W    :: 720
DEFAULT_WIN_H    :: 380
ROOT_PAD_X       :: 20
STATUS_PAD_X     :: 10
MIN_STATUS_W     :: f32(120)

CMD_TOGGLE_DEBUG :: keymap.Command(0x1001)
CMD_QUIT         :: keymap.Command(0x1002)

COLOR_BG        :: gui.Color(0x11111BFF)
COLOR_MUTED     :: gui.Color(0xA6ADC8FF)
COLOR_ACCENT    :: gui.Color(0x89B4FAFF)
COLOR_ERROR     :: gui.Color(0xF38BA8FF)
COLOR_STATUS_BG :: gui.Color(0x1E1E2EFF)

Demo_App :: struct {
	win:               ^sdl3.Window,
	ren:               ^sdl3.Renderer,
	font:              Font_Atlas,
	km:                keymap.Keymap,
	ui:                gui.Ui,
	platform:          keymap.Platform,
	start_tick:        time.Tick,

	field1:            [dynamic]u8,
	field2:            [dynamic]u8,
	clear_clicks:      int,
	show_debug_ticks:  bool,
	running:           bool,
	text_input_active: bool,
	has_last_ime_rect: bool,
	last_ime_rect:     gui.Layout_Rect,

	last_error_buf:    [512]u8,
	last_error_len:    int,

	cursors:           [gui.Cursor]^sdl3.Cursor,
	active_cursor:     gui.Cursor,
}

key_event_from_sdl :: proc(e: sdl3.KeyboardEvent) -> keymap.Key_Event {
	m: keymap.Mods
	if e.mod & sdl3.KMOD_SHIFT != sdl3.KMOD_NONE do m += {.Shift}
	if e.mod & sdl3.KMOD_CTRL != sdl3.KMOD_NONE do m += {.Ctrl}
	if e.mod & sdl3.KMOD_ALT != sdl3.KMOD_NONE do m += {.Alt}
	if e.mod & sdl3.KMOD_GUI != sdl3.KMOD_NONE do m += {.Super}
	return {key = keymap.Key(e.key), mods = m, down = e.down, repeat = e.repeat}
}

// SDL_TextEditingEvent.start is a UTF-8 character (code point) offset, or -1
// if unset (SDL_events.h). gui.input_preedit takes a UTF-8 byte offset.
utf8_rune_index_to_byte :: proc "contextless" (s: string, rune_idx: i32) -> int {
	if rune_idx < 0 do return len(s)
	idx := i32(0)
	for _, byte_off in s {
		if idx == rune_idx do return byte_off
		idx += 1
	}
	return len(s)
}

sdl_clipboard_get :: proc(user: rawptr, buf: []u8) -> (int, bool) {
	raw := sdl3.GetClipboardText()
	if raw == nil do return 0, false
	defer sdl3.free(raw)
	s := string(cstring(raw))
	if len(s) > len(buf) do return len(s), false
	copy(buf[:len(s)], s)
	return len(s), true
}

sdl_clipboard_set :: proc(user: rawptr, text: string) -> bool {
	cstr, err := strings.clone_to_cstring(text, context.temp_allocator)
	if err != nil do return false
	return sdl3.SetClipboardText(cstr)
}

format_key_status :: proc(km: ^keymap.Keymap, platform: keymap.Platform, res: keymap.Result, buf: []u8) -> string {
	switch res.kind {
	case .Unhandled:
		return "Idle"
	case .Command:
		cname, _ := keymap.command_name(km, res.command)
		sname, _ := keymap.scope_name(km, res.scope)
		return fmt.bprintf(buf, "Command(%s @ %s)", cname, sname)
	case .Pending:
		return "Pending"
	case .Unbound:
		return "Unbound"
	case .Discarded:
		return "Discarded"
	case .Ignored_Repeat:
		return "Ignored_Repeat"
	}
	return "Unknown"
}

app_init :: proc(app: ^Demo_App, font_path: string, blink_interval: time.Duration, hidden: bool) -> (err_msg: string, ok: bool) {
	app^ = {
		platform   = keymap.platform_host(),
		start_tick = time.tick_now(),
		running    = true,
	}

	if !sdl3.Init({.VIDEO}) {
		return fmt.tprintf("SDL_Init failed: %s", sdl3.GetError()), false
	}

	flags := sdl3.WindowFlags{.HIGH_PIXEL_DENSITY}
	if hidden {
		flags += {.HIDDEN}
	} else {
		flags += {.RESIZABLE}
	}

	win := sdl3.CreateWindow("gui text_field demo", DEFAULT_WIN_W, DEFAULT_WIN_H, flags)
	if win == nil {
		sdl3.Quit()
		return fmt.tprintf("SDL_CreateWindow failed: %s", sdl3.GetError()), false
	}
	app.win = win

	ren := sdl3.CreateRenderer(win, nil)
	if ren == nil {
		sdl3.DestroyWindow(win)
		sdl3.Quit()
		return fmt.tprintf("SDL_CreateRenderer failed: %s", sdl3.GetError()), false
	}
	app.ren = ren

	density := sdl3.GetWindowPixelDensity(win)
	if density <= 0 do density = 1.0
	_ = sdl3.SetRenderScale(ren, density, density)

	if ferr, fok := font_init(&app.font, ren, font_path, density); !fok {
		sdl3.DestroyRenderer(ren)
		sdl3.DestroyWindow(win)
		sdl3.Quit()
		return ferr, false
	}

	// Build keymap: gui focus + widgets text + demo app layer.
	if err := keymap.keymap_init(&app.km); err != nil {
		app_destroy(app)
		return fmt.tprintf("keymap_init failed: %v", err), false
	}
	gui.commands_register(&app.km)
	w.text_commands_register(&app.km)
	keymap.command_register(&app.km, CMD_TOGGLE_DEBUG, {name = "demo.toggle_debug", repeat = false})
	keymap.command_register(&app.km, CMD_QUIT, {name = "demo.quit", repeat = false})

	app_bindings := [?]keymap.Binding_Spec {
		{seq = "f1", command = CMD_TOGGLE_DEBUG, scope = keymap.ROOT},
		{seq = "primary+q", command = CMD_QUIT, scope = keymap.ROOT},
	}
	layers := [?]keymap.Layer {
		{source = .Default, name = "gui focus", bindings = gui.FOCUS_KEYS},
		{source = .Default, name = "gui text", bindings = w.text_keys(app.platform)},
		{source = .App, name = "demo", bindings = app_bindings[:]},
	}
	problems := keymap.keymap_build(&app.km, app.platform, layers[:])
	if !keymap.keymap_ready(&app.km) {
		for p in problems {
			fmt.eprintfln("keymap %v: %s", p.severity, p.message)
		}
		app_destroy(app)
		return "keymap_build failed", false
	}

	cfg := gui.DEFAULT_CONFIG
	cfg.keymap = &app.km
	cfg.measure_text = font_measure_text
	cfg.measure_user = &app.font
	cfg.text_carets = font_text_carets
	cfg.text_carets_user = &app.font
	cfg.clipboard_get = sdl_clipboard_get
	cfg.clipboard_set = sdl_clipboard_set
	cfg.caret_blink_interval = blink_interval

	if gerr := gui.init(&app.ui, cfg); gerr != nil {
		app_destroy(app)
		return fmt.tprintf("gui.init failed: %v", gerr), false
	}

	reserve(&app.field1, 256)
	reserve(&app.field2, 64)

	app.cursors[.Default] = sdl3.CreateSystemCursor(.DEFAULT)
	app.cursors[.Pointer] = sdl3.CreateSystemCursor(.POINTER)
	app.cursors[.Text] = sdl3.CreateSystemCursor(.TEXT)
	app.cursors[.Col_Resize] = sdl3.CreateSystemCursor(.EW_RESIZE)
	app.cursors[.Row_Resize] = sdl3.CreateSystemCursor(.NS_RESIZE)
	app.cursors[.Not_Allowed] = sdl3.CreateSystemCursor(.NOT_ALLOWED)

	return "", true
}

app_destroy :: proc(app: ^Demo_App) {
	if app.text_input_active && app.win != nil {
		_ = sdl3.StopTextInput(app.win)
		app.text_input_active = false
	}
	for c_ptr in app.cursors {
		if c_ptr != nil do sdl3.DestroyCursor(c_ptr)
	}
	delete(app.field1)
	delete(app.field2)
	gui.destroy(&app.ui)
	keymap.keymap_destroy(&app.km)
	font_destroy(&app.font)
	if app.ren != nil do sdl3.DestroyRenderer(app.ren)
	if app.win != nil do sdl3.DestroyWindow(app.win)
	sdl3.Quit()
	app^ = {}
}

// log_events (--log-events) prints every key, text, preedit and focus event
// to stderr with the SDL text input state, to see what a platform input
// method (emoji picker, IME) actually delivers.
log_events := false

// log_fields prints a field's contents after a frame whenever they changed
// (compared by length and FNV-1a hash, so any length works).
log_fields :: proc(app: ^Demo_App) {
	@(static) last: [2]struct {
		n:    int,
		hash: u64,
		seen: bool,
	}
	fields := [2]string{string(app.field1[:]), string(app.field2[:])}
	for f, i in fields {
		h := hash.fnv64a(transmute([]u8)f)
		if last[i].seen && last[i].n == len(f) && last[i].hash == h do continue
		last[i] = {len(f), h, true}
		fmt.eprintfln("frame field%d=%q (%d bytes)", i + 1, f, len(f))
	}
}

log_event :: proc(app: ^Demo_App, ev: ^sdl3.Event) {
	active := sdl3.TextInputActive(app.win)
	#partial switch ev.type {
	case .KEY_DOWN, .KEY_UP:
		fmt.eprintfln("event %v key=0x%x mod=0x%x repeat=%v text_input_active=%v", ev.type, u32(ev.key.key), transmute(u16)ev.key.mod, ev.key.repeat, active)
	case .TEXT_EDITING:
		s := string(ev.edit.text) if ev.edit.text != nil else ""
		fmt.eprintfln("event TEXT_EDITING text=%q bytes=%x start=%d length=%d text_input_active=%v", s, transmute([]u8)s, ev.edit.start, ev.edit.length, active)
	case .TEXT_INPUT:
		s := string(ev.text.text) if ev.text.text != nil else ""
		fmt.eprintfln("event TEXT_INPUT text=%q bytes=%x text_input_active=%v", s, transmute([]u8)s, active)
	case .WINDOW_FOCUS_GAINED, .WINDOW_FOCUS_LOST:
		fmt.eprintfln("event %v text_input_active=%v", ev.type, active)
	}
}

app_handle_event :: proc(app: ^Demo_App, ev: ^sdl3.Event) {
	if log_events do log_event(app, ev)
	#partial switch ev.type {
	case .QUIT:
		app.running = false

	case .WINDOW_RESIZED, .WINDOW_PIXEL_SIZE_CHANGED, .WINDOW_DISPLAY_SCALE_CHANGED, .WINDOW_EXPOSED, .WINDOW_SHOWN:
		density := sdl3.GetWindowPixelDensity(app.win)
		if density > 0 {
			font_set_density(&app.font, density)
			_ = sdl3.SetRenderScale(app.ren, density, density)
		}
		gui.invalidate(&app.ui)

	case .MOUSE_MOTION:
		gui.input_mouse_move(&app.ui, ev.motion.x, ev.motion.y)

	case .MOUSE_BUTTON_DOWN:
		if ev.button.button == sdl3.BUTTON_LEFT {
			gui.input_mouse_move(&app.ui, ev.button.x, ev.button.y)
			gui.input_mouse_button(&app.ui, true, ev.button.clicks)
		}

	case .MOUSE_BUTTON_UP:
		if ev.button.button == sdl3.BUTTON_LEFT {
			gui.input_mouse_move(&app.ui, ev.button.x, ev.button.y)
			gui.input_mouse_button(&app.ui, false, ev.button.clicks)
		}

	case .KEY_DOWN, .KEY_UP:
		kev := key_event_from_sdl(ev.key)
		gui.input_key(&app.ui, kev.key, kev.down, kev.mods, kev.repeat)

	case .TEXT_EDITING:
		s := string(ev.edit.text) if ev.edit.text != nil else ""
		caret_byte := utf8_rune_index_to_byte(s, ev.edit.start)
		gui.input_preedit(&app.ui, s, caret_byte)

	case .TEXT_INPUT:
		s := string(ev.text.text) if ev.text.text != nil else ""
		// Clear any lingering preedit before committing text (no-op if already cleared).
		gui.input_preedit(&app.ui, "", 0)
		gui.input_text(&app.ui, s)
	}
}

app_sync_platform_state :: proc(app: ^Demo_App) {
	ime_r, want_text := gui.text_input_wanted(&app.ui)
	if want_text && !app.text_input_active {
		ok := sdl3.StartTextInput(app.win)
		if log_events do fmt.eprintfln("StartTextInput ok=%v", ok)
		app.text_input_active = true
		app.has_last_ime_rect = false
	} else if !want_text && app.text_input_active {
		ok := sdl3.StopTextInput(app.win)
		if log_events do fmt.eprintfln("StopTextInput ok=%v", ok)
		gui.input_preedit(&app.ui, "", 0)
		app.text_input_active = false
		app.has_last_ime_rect = false
	}

	if want_text {
		if !app.has_last_ime_rect || ime_r != app.last_ime_rect {
			sdl_r := sdl3.Rect {
				x = c.int(ime_r.x),
				y = c.int(ime_r.y),
				w = max(c.int(ime_r.w), 1),
				h = max(c.int(ime_r.h), 1),
			}
			_ = sdl3.SetTextInputArea(app.win, &sdl_r, 0)
			app.last_ime_rect = ime_r
			app.has_last_ime_rect = true
		}
	}

	if app.ui.cursor != app.active_cursor {
		app.active_cursor = app.ui.cursor
		if cur := app.cursors[app.active_cursor]; cur != nil {
			_ = sdl3.SetCursor(cur)
		}
	}
}

@(private = "file")
trim_line_end :: proc "contextless" (s: string) -> string {
	end := len(s)
	for end > 0 {
		ch := s[end - 1]
		if ch == ' ' || ch == '\r' || ch == '\n' {
			end -= 1
		} else {
			break
		}
	}
	return s[:end]
}

@(private = "file")
emit_wrapped_line :: proc(app: ^Demo_App, id_prefix: string, line_idx: int, line: string, color: gui.Color, font_size: f32, loc: runtime.Source_Code_Location) {
	id := fmt.tprintf("%s_%d", id_prefix, line_idx)
	gui.node_open(&app.ui, id, {}, {text_color = color, font_size = font_size}, line, key = u64(line_idx), loc = loc)
	gui.node_close(&app.ui)
}

// emit_wrapped_text splits text into lines fitting within max_w using UAX #14
// line break opportunities and font_measure_text, falling back to UAX #29
// grapheme boundaries when a single unbreakable segment exceeds max_w.
@(private = "file")
emit_wrapped_text :: proc(app: ^Demo_App, id_prefix: string, text: string, max_w: f32, color: gui.Color, font_size: f32, loc := #caller_location) {
	if len(text) == 0 do return

	line_start := 0
	last_fit_end := 0
	line_idx := 0

	it := linebreak.iterator_make(text)
	for pos, kind in linebreak.iterator_next(&it) {
		cand := trim_line_end(text[line_start:pos])
		if font_measure_text(&app.font, cand, font_size).x <= max_w {
			last_fit_end = pos
			if kind == .Mandatory {
				emit_wrapped_line(app, id_prefix, line_idx, cand, color, font_size, loc)
				line_idx += 1
				line_start = pos
				last_fit_end = pos
			}
			continue
		}

		// Candidate exceeded max_w. Flush up to the last fitting break if we have one.
		if last_fit_end > line_start {
			emit_wrapped_line(app, id_prefix, line_idx, trim_line_end(text[line_start:last_fit_end]), color, font_size, loc)
			line_idx += 1
			line_start = last_fit_end
			last_fit_end = line_start
		}

		// If the remaining unbreakable segment text[line_start:pos] still exceeds
		// max_w, split it at UAX #29 grapheme boundaries until the tail fits.
		for line_start < pos {
			rem := trim_line_end(text[line_start:pos])
			if font_measure_text(&app.font, rem, font_size).x <= max_w {
				break
			}
			// Always advance by at least one grapheme to guarantee progress.
			g_end := min(segment.grapheme_next(text, line_start), pos)
			for g_end < pos {
				g_next := min(segment.grapheme_next(text, g_end), pos)
				if font_measure_text(&app.font, trim_line_end(text[line_start:g_next]), font_size).x > max_w {
					break
				}
				g_end = g_next
			}
			emit_wrapped_line(app, id_prefix, line_idx, trim_line_end(text[line_start:g_end]), color, font_size, loc)
			line_idx += 1
			line_start = g_end
		}

		last_fit_end = pos
		if kind == .Mandatory && line_start < pos {
			rem := trim_line_end(text[line_start:pos])
			if len(rem) > 0 {
				emit_wrapped_line(app, id_prefix, line_idx, rem, color, font_size, loc)
				line_idx += 1
			}
			line_start = pos
			last_fit_end = pos
		}
	}
}

app_step_frame :: proc(app: ^Demo_App, now: time.Duration) {
	win_w, win_h: c.int
	_ = sdl3.GetWindowSize(app.win, &win_w, &win_h)
	if win_w <= 0 do win_w = DEFAULT_WIN_W
	if win_h <= 0 do win_h = DEFAULT_WIN_H

	font_frame_begin(&app.font)
	gui.frame_begin(&app.ui, f32(win_w), f32(win_h), now)
	defer if log_events do log_fields(app)

	// Root-scoped demo commands (F1 debug toggle, primary+Q quit).
	if gui.command_received(&app.ui, 0, CMD_TOGGLE_DEBUG) {
		app.show_debug_ticks = !app.show_debug_ticks
	}
	if gui.command_received(&app.ui, 0, CMD_QUIT) {
		app.running = false
	}

	root_style := gui.Style {
		direction = .Column,
		width     = gui.pct(100),
		height    = gui.pct(100),
		padding   = {left = gui.px(ROOT_PAD_X), right = gui.px(ROOT_PAD_X), top = gui.px(16), bottom = gui.px(16)},
		row_gap   = gui.px(12),
	}
	if w.box(&app.ui, root_style, {bg = COLOR_BG}) {
		// Header
		gui.node_open(&app.ui, "header", {}, {text_color = COLOR_ACCENT, font_size = 15}, "gui text_field demo  (Tab: focus | F1: grapheme ticks | Cmd/Ctrl+Q: quit)")
		gui.node_close(&app.ui)

		// Field 1: placeholder, unlimited length
		f1_focused := false
		if w.column(&app.ui, gap = 4) {
			gui.node_open(&app.ui, "f1_label", {}, {text_color = COLOR_MUTED, font_size = 13}, "Field 1 (placeholder, unlimited bytes):")
			gui.node_close(&app.ui)
			r1 := w.text_field(
				&app.ui,
				&app.field1,
				{
					placeholder = "Type here (IME, CJK, emoji, accents)...",
					style       = {width = gui.pct(100)},
					font_size   = 16,
				},
			)
			f1_focused = .Focused in r1
			if .Changed in r1 {
				app.last_error_len = 0
			}
		}

		// Field 2: max_len = 10 bytes
		f2_focused := false
		if w.column(&app.ui, gap = 4) {
			gui.node_open(&app.ui, "f2_label", {}, {text_color = COLOR_MUTED, font_size = 13}, "Field 2 (max_len = 10 UTF-8 bytes):")
			gui.node_close(&app.ui)
			r2 := w.text_field(
				&app.ui,
				&app.field2,
				{
					placeholder = "Up to 10 bytes",
					max_len     = 10,
					style       = {width = gui.pct(100)},
					font_size   = 16,
				},
			)
			f2_focused = .Focused in r2
			if .Changed in r2 {
				app.last_error_len = 0
			}
		}

		// Action row: one button + mode indicators
		if w.row(&app.ui, gap = 12) {
			btn_r := w.button(&app.ui, "Clear Fields")
			if .Clicked in btn_r {
				clear(&app.field1)
				clear(&app.field2)
				app.clear_clicks += 1
				app.last_error_len = 0
			}

			blink_ms := i64(app.ui.cfg.caret_blink_interval / time.Millisecond)
			info_str := fmt.tprintf(
				"Clicks: %d  |  F1 ticks: %s  |  Blink: %dms  |  Density: %.1fx",
				app.clear_clicks,
				"ON" if app.show_debug_ticks else "OFF",
				blink_ms,
				app.font.density,
			)
			w.text(&app.ui, info_str)
		}

		// Drain any accumulated gui errors into the status line.
		if errs := gui.errors_take(&app.ui); len(errs) > 0 {
			if log_events do for e in errs do fmt.eprintfln("gui error: %s", e)
			pos := 0
			for e, idx in errs {
				if idx > 0 && pos + 2 < len(app.last_error_buf) {
					pos += copy(app.last_error_buf[pos:], "; ")
				}
				if pos >= len(app.last_error_buf) do break
				pos += copy(app.last_error_buf[pos:], e)
			}
			app.last_error_len = pos
		}

		// Status bar
		status_style := gui.Style {
			direction = .Column,
			width     = gui.pct(100),
			padding   = {left = gui.px(STATUS_PAD_X), right = gui.px(STATUS_PAD_X), top = gui.px(8), bottom = gui.px(8)},
			row_gap   = gui.px(4),
		}
		status_max_w := max(f32(win_w) - f32(2 * ROOT_PAD_X + 2 * STATUS_PAD_X), MIN_STATUS_W)
		if w.box(&app.ui, status_style, {bg = COLOR_STATUS_BG, radius = 4}) {
			ks_buf: [128]u8
			ks := format_key_status(&app.km, app.platform, gui.key_status(&app.ui), ks_buf[:])
			focus_name := "none"
			active_bytes := 0
			if f1_focused {
				focus_name = "field1"
				active_bytes = len(app.field1)
			} else if f2_focused {
				focus_name = "field2"
				active_bytes = len(app.field2)
			}
			pre_str, pre_caret := gui.preedit(&app.ui)
			status_line := fmt.tprintf(
				"Key: %s  |  Focus: %s (%d B)  |  f1=%dB f2=%d/10B  |  IME: %s",
				ks,
				focus_name,
				active_bytes,
				len(app.field1),
				len(app.field2),
				fmt.tprintf("%q@%d", pre_str, pre_caret) if len(pre_str) > 0 else ("on" if app.text_input_active else "off"),
			)
			emit_wrapped_text(app, "status_line", status_line, status_max_w, w.THEME.text, w.THEME.font_size)

			// text/core reports from the previous frame (font_frame_end).
			ts := app.font.shown
			text_line := fmt.tprintf(
				"Text: %d faces  |  missing graphemes: %d (over face capacity: %d)  |  shape errors: %d (last %v)  |  atlas errors: %d",
				app.font.lib.face_count,
				ts.missing,
				ts.over_capacity,
				ts.shape_errors,
				ts.last_error,
				ts.atlas_errors,
			)
			text_ok := ts.missing == 0 && ts.shape_errors == 0 && ts.atlas_errors == 0
			emit_wrapped_text(app, "text_status", text_line, status_max_w, COLOR_MUTED if text_ok else COLOR_ERROR, 13)

			if app.last_error_len > 0 {
				err_line := fmt.tprintf("Error: %s", string(app.last_error_buf[:app.last_error_len]))
				emit_wrapped_text(app, "error_text", err_line, status_max_w, COLOR_ERROR, 13)
			}
		}
	}

	gui.frame_end(&app.ui)
	app_sync_platform_state(app)

	_ = sdl3.SetRenderDrawColor(app.ren, 0x11, 0x11, 0x1B, 0xFF)
	_ = sdl3.RenderClear(app.ren)
	render_gui_commands(app.ren, &app.font, gui.commands(&app.ui), app.show_debug_ticks)
	_ = sdl3.RenderPresent(app.ren)
	if font_frame_end(&app.font) {
		// The status line printed other totals: draw it again with these.
		gui.invalidate(&app.ui)
	}
}

run_interactive :: proc(font_path: string, blink_interval: time.Duration) -> int {
	app: Demo_App
	if err_msg, ok := app_init(&app, font_path, blink_interval, hidden = false); !ok {
		fmt.eprintln(err_msg)
		return 1
	}
	defer app_destroy(&app)

	app_step_frame(&app, 0)
	free_all(context.temp_allocator)

	ev: sdl3.Event
	for app.running {
		got_event := false
		now := time.tick_since(app.start_tick)
		if gui.wants_frame(&app.ui, now) {
			got_event = sdl3.PollEvent(&ev)
		} else if deadline, ok := gui.next_wake(&app.ui); ok {
			rem := deadline - now
			if rem > 0 {
				wait_ms_64 := (rem + time.Millisecond - 1) / time.Millisecond
				wait_ms := i32(min(wait_ms_64, time.Duration(max(i32))))
				got_event = sdl3.WaitEventTimeout(&ev, wait_ms)
			}
		} else {
			got_event = sdl3.WaitEvent(&ev)
		}

		if got_event {
			app_handle_event(&app, &ev)
			for sdl3.PollEvent(&ev) {
				app_handle_event(&app, &ev)
			}
		}

		if !app.running do break

		now = time.tick_since(app.start_tick)
		if gui.wants_frame(&app.ui, now) {
			app_step_frame(&app, now)
			// Follow-up frames when layout (Reads_Size), focus change, or a split
			// key batch asked for one immediately.
			for _ in 0 ..< 4 {
				now = time.tick_since(app.start_tick)
				if !app.running || !gui.wants_frame(&app.ui, now) do break
				app_step_frame(&app, now)
			}
		}
		free_all(context.temp_allocator)
	}
	return 0
}

// ---------------------------------------------------------------------------
// --smoke: hidden real SDL3 window + SDL_PushEvent scripted verification
// Note: synthetic SDL events verify the demo's event/clipboard/gui wiring, NOT
// a real OS IME. Real IME must be tested interactively.

@(private = "file")
push_key :: proc(win_id: sdl3.WindowID, key: sdl3.Keycode, mod: sdl3.Keymod = sdl3.KMOD_NONE) {
	ev_down := sdl3.Event {
		key = {
			type     = .KEY_DOWN,
			windowID = win_id,
			key      = key,
			mod      = mod,
			down     = true,
		},
	}
	ev_up := sdl3.Event {
		key = {
			type     = .KEY_UP,
			windowID = win_id,
			key      = key,
			mod      = mod,
			down     = false,
		},
	}
	_ = sdl3.PushEvent(&ev_down)
	_ = sdl3.PushEvent(&ev_up)
}

@(private = "file")
push_text :: proc(win_id: sdl3.WindowID, text: cstring) {
	ev := sdl3.Event {
		text = {
			type     = .TEXT_INPUT,
			windowID = win_id,
			text     = text,
		},
	}
	_ = sdl3.PushEvent(&ev)
}

@(private = "file")
push_preedit :: proc(win_id: sdl3.WindowID, text: cstring, start: i32) {
	ev := sdl3.Event {
		edit = {
			type     = .TEXT_EDITING,
			windowID = win_id,
			text     = text,
			start    = start,
			length   = 0,
		},
	}
	_ = sdl3.PushEvent(&ev)
}

@(private = "file")
pump_and_step :: proc(app: ^Demo_App, now: ^time.Duration) {
	ev: sdl3.Event
	for sdl3.PollEvent(&ev) {
		app_handle_event(app, &ev)
	}
	now^ += 16 * time.Millisecond
	app_step_frame(app, now^)
	// Run a second frame to let focus/Reads_Size settle.
	now^ += 16 * time.Millisecond
	app_step_frame(app, now^)
}

run_smoke :: proc(font_path: string, blink_interval: time.Duration) -> int {
	app: Demo_App
	if err_msg, ok := app_init(&app, font_path, blink_interval, hidden = true); !ok {
		fmt.eprintfln("smoke init failed: %s", err_msg)
		return 1
	}
	defer app_destroy(&app)

	// Save and restore the user's real clipboard so smoke tests don't clobber it.
	saved_clip: string
	had_saved_clip := false
	if raw := sdl3.GetClipboardText(); raw != nil {
		saved_clip = strings.clone(string(cstring(raw)))
		had_saved_clip = true
		sdl3.free(raw)
	}
	defer {
		if had_saved_clip {
			if cstr, err := strings.clone_to_cstring(saved_clip, context.temp_allocator); err == nil {
				_ = sdl3.SetClipboardText(cstr)
			}
			delete(saved_clip)
		}
	}

	win_id := sdl3.GetWindowID(app.win)
	primary_mod := sdl3.KMOD_LGUI if app.platform == .Mac else sdl3.KMOD_LCTRL
	now: time.Duration = 0

	// 1. Initial layout frame + Tab to focus Field 1.
	app_step_frame(&app, now)
	push_key(win_id, sdl3.K_TAB)
	pump_and_step(&app, &now)
	ime_r, want_text := gui.text_input_wanted(&app.ui)
	if !want_text || !app.text_input_active || ime_r.w <= 0 || ime_r.h <= 0 {
		fmt.eprintfln("smoke FAIL: expected field1 text_input_wanted & active (want=%v, active=%v, rect=%v)", want_text, app.text_input_active, ime_r)
		return 1
	}
	if blink_interval > 0 {
		deadline, wake_ok := gui.next_wake(&app.ui)
		if !wake_ok || deadline <= now || gui.wants_frame(&app.ui, now) {
			fmt.eprintfln("smoke FAIL: expected next_wake > now and wants_frame=false (ok=%v, deadline=%v, now=%v, wants=%v)", wake_ok, deadline, now, gui.wants_frame(&app.ui, now))
			return 1
		}
	}

	// 2. Text input: "Hello "
	push_text(win_id, "Hello ")
	pump_and_step(&app, &now)
	if string(app.field1[:]) != "Hello " {
		fmt.eprintfln("smoke FAIL: after text input got %q, want %q", string(app.field1[:]), "Hello ")
		return 1
	}

	// 3. Synthetic preedit then commit: "にほん" -> "日本"
	push_preedit(win_id, "にほん", 3)
	pump_and_step(&app, &now)
	pre_str, pre_caret := gui.preedit(&app.ui)
	if pre_str != "にほん" || pre_caret != len("にほん") {
		fmt.eprintfln("smoke FAIL: preedit got %q@%d, want %q@%d", pre_str, pre_caret, "にほん", len("にほん"))
		return 1
	}
	if string(app.field1[:]) != "Hello " {
		fmt.eprintfln("smoke FAIL: preedit mutated buffer to %q", string(app.field1[:]))
		return 1
	}
	push_preedit(win_id, "", 0)
	push_text(win_id, "日本")
	pump_and_step(&app, &now)
	if string(app.field1[:]) != "Hello 日本" {
		fmt.eprintfln("smoke FAIL: after commit got %q, want %q", string(app.field1[:]), "Hello 日本")
		return 1
	}

	// 4. Select all (Cmd/Ctrl+A) and Copy (Cmd/Ctrl+C) -> verify real SDL clipboard.
	push_key(win_id, sdl3.K_A, primary_mod)
	pump_and_step(&app, &now)
	push_key(win_id, sdl3.K_C, primary_mod)
	pump_and_step(&app, &now)

	clip_buf: [256]u8
	cn, cok := sdl_clipboard_get(nil, clip_buf[:])
	if !cok || string(clip_buf[:cn]) != "Hello 日本" {
		fmt.eprintfln("smoke FAIL: clipboard got (%v) %q, want %q", cok, string(clip_buf[:cn]), "Hello 日本")
		return 1
	}

	// 5. Tab to Field 2 (max_len=10), paste 12-byte clipboard -> rejected, error reported.
	push_key(win_id, sdl3.K_TAB)
	pump_and_step(&app, &now)
	if _, want2 := gui.text_input_wanted(&app.ui); !want2 {
		fmt.eprintln("smoke FAIL: Tab did not keep text_input_wanted on field2")
		return 1
	}
	push_key(win_id, sdl3.K_V, primary_mod)
	pump_and_step(&app, &now)
	if len(app.field2) != 0 {
		fmt.eprintfln("smoke FAIL: field2 accepted over-max_len paste: %q", string(app.field2[:]))
		return 1
	}
	if app.last_error_len == 0 || !strings.contains(string(app.last_error_buf[:app.last_error_len]), "max_len") {
		fmt.eprintfln("smoke FAIL: expected max_len error, got %q", string(app.last_error_buf[:app.last_error_len]))
		return 1
	}

	// 6. Type "ok" in Field 2, select all, copy, Shift+Tab back to Field 1, move to end, paste.
	push_text(win_id, "ok")
	pump_and_step(&app, &now)
	push_key(win_id, sdl3.K_A, primary_mod)
	pump_and_step(&app, &now)
	push_key(win_id, sdl3.K_C, primary_mod)
	pump_and_step(&app, &now)

	push_key(win_id, sdl3.K_TAB, sdl3.KMOD_LSHIFT)
	pump_and_step(&app, &now)
	if _, want1 := gui.text_input_wanted(&app.ui); !want1 {
		fmt.eprintln("smoke FAIL: Shift+Tab did not keep text_input_wanted on field1")
		return 1
	}
	if app.platform == .Mac {
		push_key(win_id, sdl3.K_RIGHT, sdl3.KMOD_LGUI)
	} else {
		push_key(win_id, sdl3.K_END)
	}
	pump_and_step(&app, &now)
	push_key(win_id, sdl3.K_V, primary_mod)
	pump_and_step(&app, &now)
	if string(app.field1[:]) != "Hello 日本ok" {
		fmt.eprintfln("smoke FAIL: after paste into field1 got %q, want %q", string(app.field1[:]), "Hello 日本ok")
		return 1
	}

	// 6b. Mixed scripts and the TC2 emoji samples, typed as one text input.
	if !smoke_mixed_text(&app, win_id, &now) do return 1

	// 7. Toggle F1 debug overlay and render a frame.
	push_key(win_id, sdl3.K_F1)
	pump_and_step(&app, &now)
	if !app.show_debug_ticks {
		fmt.eprintln("smoke FAIL: F1 did not toggle debug ticks")
		return 1
	}

	// 8. Tab past Field 2 onto Clear Fields button -> SDL_StopTextInput must fire and next_wake clears.
	push_key(win_id, sdl3.K_TAB)
	pump_and_step(&app, &now)
	push_key(win_id, sdl3.K_TAB)
	pump_and_step(&app, &now)
	_, want_btn := gui.text_input_wanted(&app.ui)
	_, wake_btn := gui.next_wake(&app.ui)
	if want_btn || app.text_input_active || wake_btn {
		fmt.eprintfln(
			"smoke FAIL: expected button focus to stop text input and wake (want=%v active=%v wake=%v)",
			want_btn,
			app.text_input_active,
			wake_btn,
		)
		return 1
	}

	fmt.printfln(
		"smoke PASS: field1=%q field2=%q clipboard=%q faces=%d color_glyphs=%d",
		string(app.field1[:]),
		string(app.field2[:]),
		"ok",
		app.font.lib.face_count,
		app.font.atlases[.Color].uploads,
	)
	return 0
}

// Latin, 日本語, Arabic letters and the 13 TC2 emoji samples (Unicode 18.0
// emoji-test.txt, as pinned in packages/text/core/tests/core_test.odin). It
// ends with the ZWJ family then the flag of Indonesia, which the Backspace
// checks remove one grapheme at a time.
SMOKE_ZWJ_FAMILY :: "\U0001F468\u200D\U0001F469\u200D\U0001F467\u200D\U0001F466"
SMOKE_FLAG_ID    :: "\U0001F1EE\U0001F1E9"
SMOKE_MIXED_HEAD :: " Latin 日本語 العربية " +
	"\U0001F600\U0001F680\u2764\uFE0F\u2600\uFE0F1\uFE0F\u20E3#\uFE0F\u20E3" +
	"\U0001F1EF\U0001F1F5\U0001F44D\U0001F3FD\U0001F44B\U0001F3FB" +
	"\U0001F469\u200D\U0001F4BB\U0001F468\u200D\U0001F680"
SMOKE_MIXED      :: SMOKE_MIXED_HEAD + SMOKE_ZWJ_FAMILY + SMOKE_FLAG_ID
SMOKE_FIELD1     :: "Hello 日本ok"

// smoke_mixed_text types SMOKE_MIXED at the end of field 1 (focused, caret at
// the end), checks the shaped line and the carets, then Backspaces the flag
// and the ZWJ family, one whole grapheme each.
@(private = "file")
smoke_mixed_text :: proc(app: ^Demo_App, win_id: sdl3.WindowID, now: ^time.Duration) -> bool {
	push_text(win_id, SMOKE_MIXED)
	pump_and_step(app, now)
	want := SMOKE_FIELD1 + SMOKE_MIXED
	got := string(app.field1[:])
	if got != want {
		fmt.eprintfln("smoke FAIL: after mixed text input got %q, want %q", got, want)
		return false
	}

	graphemes := 0
	for pos := 0; pos < len(got); graphemes += 1 do pos = segment.grapheme_next(got, pos)
	carets: [MAX_LINE_CARETS]f32
	n, ok := font_text_carets(&app.font, got, 16, carets[:])
	if !ok || n != graphemes + 1 {
		fmt.eprintfln("smoke FAIL: text_carets count %d (ok=%v), want graphemes + 1 = %d", n, ok, graphemes + 1)
		return false
	}
	for i in 1 ..< n {
		if carets[i] < carets[i - 1] {
			fmt.eprintfln("smoke FAIL: caret %d at %v is left of caret %d at %v", i, carets[i], i - 1, carets[i - 1])
			return false
		}
	}

	line, err := text_shape(&app.font, got, 16, carets[:])
	if err != .None {
		fmt.eprintfln("smoke FAIL: shape_line on field 1: %v", err)
		return false
	}
	if line.carets[len(line.carets) - 1] != line.width || line.width != carets[n - 1] {
		fmt.eprintfln("smoke FAIL: last caret %v, line width %v differ", line.carets[len(line.carets) - 1], line.width)
		return false
	}
	when ODIN_OS == .Darwin {
		// macOS ships fonts for every grapheme of SMOKE_MIXED.
		if line.missing_graphemes != 0 || line.over_capacity_graphemes != 0 {
			fmt.eprintfln("smoke FAIL: missing_graphemes=%d over_capacity_graphemes=%d, want 0", line.missing_graphemes, line.over_capacity_graphemes)
			return false
		}
		for g in line.glyphs {
			if g.glyph_id == 0 {
				fmt.eprintfln("smoke FAIL: .notdef glyph at byte %d", g.cluster)
				return false
			}
		}
		// The frames drawn so far: nothing missing, failed or dropped, and the
		// emoji went through the color atlas.
		ts := app.font.shown
		if ts.missing != 0 || ts.shape_errors != 0 || ts.atlas_errors != 0 {
			fmt.eprintfln("smoke FAIL: drawn text stats %v, want all 0", ts)
			return false
		}
		if app.font.atlases[.Color].uploads == 0 {
			fmt.eprintln("smoke FAIL: no color glyph reached the color atlas")
			return false
		}
	}

	push_key(win_id, sdl3.K_BACKSPACE)
	pump_and_step(app, now)
	want = SMOKE_FIELD1 + SMOKE_MIXED_HEAD + SMOKE_ZWJ_FAMILY
	if string(app.field1[:]) != want {
		fmt.eprintfln("smoke FAIL: Backspace over the flag got %q, want %q", string(app.field1[:]), want)
		return false
	}
	push_key(win_id, sdl3.K_BACKSPACE)
	pump_and_step(app, now)
	want = SMOKE_FIELD1 + SMOKE_MIXED_HEAD
	if string(app.field1[:]) != want {
		fmt.eprintfln("smoke FAIL: Backspace over the ZWJ family got %q, want %q", string(app.field1[:]), want)
		return false
	}
	return true
}

run :: proc() -> int {
	font_path := DEFAULT_FONT
	blink_interval := gui.DEFAULT_CARET_BLINK_INTERVAL
	smoke := false

	args := os.args[1:]
	for i := 0; i < len(args); i += 1 {
		switch args[i] {
		case "--font":
			if i + 1 >= len(args) {
				fmt.eprintln("missing path after --font")
				return 2
			}
			i += 1
			font_path = args[i]
		case "--blink":
			if i + 1 >= len(args) {
				fmt.eprintln("missing milliseconds after --blink")
				return 2
			}
			i += 1
			ms, ok := strconv.parse_int(args[i])
			if !ok || ms < 0 {
				fmt.eprintfln("invalid --blink value %q (expected non-negative integer ms)", args[i])
				return 2
			}
			blink_interval = time.Duration(ms) * time.Millisecond
		case "--smoke":
			smoke = true
		case "--log-events":
			log_events = true
		case "-h", "--help":
			fmt.println("Usage: text_field_demo [--font <path>] [--blink <ms>] [--smoke] [--log-events]")
			return 0
		case:
			fmt.eprintfln("unknown argument %q", args[i])
			return 2
		}
	}

	if smoke {
		return run_smoke(font_path, blink_interval)
	}
	return run_interactive(font_path, blink_interval)
}

main :: proc() {
	os.exit(run())
}
