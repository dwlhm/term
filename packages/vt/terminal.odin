package vt

import "base:runtime"
import cursor "cursor"
import cell "cell"
import damage "damage"
import egc "egc"
import extension "extension"
import grid "grid"
import parser "parser"
import palette "palette"

Cursor_Shape :: parser.Cursor_Shape
VERSION :: parser.TERM_VERSION
Cell_Flag    :: cell.Cell_Flag
Style_Flag   :: cell.Style_Flag

Terminal :: struct {
	// `alt_grid` holds the inactive buffer (primary while the alternate screen is
	// active); `grid` is always the buffer the parser writes into.
	alt_grid:   grid.Grid,
	grid:       grid.Grid,
	alt_damage: damage.Damage_Tracker,
	damage:     damage.Damage_Tracker,
	egc_pool:   egc.Egc_Pool,
	hyperlinks: extension.Hyperlink_Table,
	extensions: extension.Terminal_Extension_Registry,
	parser:     parser.Parser,
	rows:       int,
	cols:       int,
	// Window title from OSC 0/2 and icon name from OSC 0/1, kept as VT state
	// so a paint can restore them.
	title_buf:          [256]u8,
	title_len:          int,
	icon_buf:           [256]u8,
	icon_len:           int,
	surfaces:           [dynamic]Terminal_Surface,
	root_cell_rect:     [4]int,
	root_norm_rect:     [4]f32,
	active_surface_id:  u16,
	focused_surface_id: u16,
	focus_requested:    bool,
	surface_cells_used: int,
	// Fallback surfaces are drawn as Kitty quads when no app layer slot is
	// available. The app marks them each frame; the renderer reads this set.
	fallback_surface_ids: [MAX_SURFACES]bool,
	surfaces_dirty:       bool,
	// retarget: the output target changed or t.surfaces moved, so the parser
	// running now may be stale; every parser's stop points here.
	retarget:           bool,
	notify_ctx:         extension.Osc_Notify_Context,
	progress:           extension.Terminal_Progress, // OSC 9;4
	icon_image_id:      u32, // OSC 8403: pinned KGP image id for the program's icon (0 = none)
	clipboard_ctx:      extension.Osc_52_Context,
	// colors: the dynamic colours programs set (OSC 10/11/12, reset by
	// 110/111/112). The core parses them; a viewer gets them in frames.
	colors:             extension.Osc_Color_Config,
	on_clear:          proc(user: rawptr, mode: int),
	on_alt_screen:      proc(user: rawptr, enter: bool),
	user_data:          rawptr,
	// session_id is the core id of the session this Terminal serves; it scopes
	// the SHM names a surface-bound image may read. Set it before registering
	// the Kitty extension, or through terminal_set_session_id after.
	session_id:         u32,
	outbox:               [dynamic]Terminal_Event, // terminal_events.odin
	outbox_dropped:       int,                     // effects the full outbox turned away since the last take
	effect_mask:          Effect_Mask,             // which Effect kinds are queued into outbox
	allow_clipboard_read: bool,                    // opt-in OSC 52 "?" async clipboard read (default false)
	next_req_id:          u64,                     // monotonic Request_Id counter
	pending_clip_reads:   [TERMINAL_ASYNC_REPLY_MAX]_Pending_Clipboard_Read,
	// now_ms: the embedder's clock (unix ms) at the bytes it feeds next
	// (terminal_set_clock); the engine reads no clock of its own. 0 = unknown.
	now_ms:             i64,
	// media: how Kitty file and shared-memory transfers reach their bytes
	// (terminal_set_media_loader); none = they fail as unreadable.
	media:              extension.Media_Loader,
	allocator:          runtime.Allocator,
}

terminal_init :: proc(t: ^Terminal, rows, cols: int, allocator: runtime.Allocator = context.allocator) {
	if t == nil do return
	t.rows = max(1, rows)
	t.cols = max(1, cols)
	t.allocator = allocator

	grid.grid_init(&t.grid, t.rows, t.cols, allocator)
	// The alternate screen never contributes scrollback.
	grid.grid_init(&t.alt_grid, t.rows, t.cols, allocator, 0)
	damage.damage_init(&t.damage, t.rows, t.cols, allocator)
	damage.damage_init(&t.alt_damage, t.rows, t.cols, allocator)
	egc.egc_pool_init(&t.egc_pool, allocator)
	t.egc_pool.on_full, t.egc_pool.user = _terminal_egc_live, t
	extension.registry_init(&t.extensions)
	extension.hyperlinks_init(&t.hyperlinks, _terminal_set_active_link, allocator)
	parser.parser_init(&t.parser, t.rows, t.cols)
	t.parser.egc_pool = &t.egc_pool
	t.parser.on_osc = _terminal_on_osc
	t.parser.on_csi = _terminal_on_csi
	t.parser.on_apc = _terminal_on_apc
	t.parser.on_dcs = _terminal_on_dcs
	t.parser.on_clear = _terminal_on_clear
	t.parser.on_scroll = _terminal_on_scroll
	t.parser.on_alt_screen = _terminal_on_alt_screen
	t.parser.on_bell = _terminal_on_bell
	_ = extension.registry_register_osc(&t.extensions, 8, extension.osc_8_handler, rawptr(&t.hyperlinks))
	t.parser.user_data = rawptr(t)
	t.parser.stop = &t.retarget
	_terminal_events_init(t)
	t.colors.responder = terminal_emit_response
	terminal_set_theme(t, palette.PALETTE_DEFAULT)
	t.root_cell_rect = {0, 0, t.cols, t.rows}
	t.root_norm_rect = {0, 0, 1, 1}
}

_terminal_set_active_link :: proc(term: rawptr, link_id: u16) {
	if term == nil do return
	t := (^Terminal)(term)
	t.parser.active_link = link_id
}

// terminal_link_uri resolves an OSC 8 link id to its URI ("" when unknown).
terminal_link_uri :: proc(t: ^Terminal, link_id: u16) -> string {
	if t == nil do return ""
	return extension.hyperlinks_uri(&t.hyperlinks, link_id)
}

terminal_cell_hyperlink :: proc(t: ^Terminal, row, col: int) -> (link_id: u16, uri: string) {
	id := terminal_cell_link_id(t, row, col)
	if id == 0 do return 0, ""
	return id, terminal_link_uri(t, id)
}

// terminal_cell_link_id returns the OSC 8 link id stored beside a cell (0 when
// none), without resolving the URI string.
terminal_cell_link_id :: proc(t: ^Terminal, row, col: int) -> u16 {
	if t == nil do return 0
	cell_value := terminal_get_cell(t, row, col)
	if .Has_Hyperlink not_in cell_value.flags do return 0
	dc := terminal_get_direct_color(t, row, col)
	return dc.link_id
}

// terminal_hyperlink_span returns the contiguous run of cells on `row` that
// share the OSC 8 link under `col` (inclusive). It expands across spaces so
// hover highlighting and underlines stay continuous.
terminal_hyperlink_span :: proc(t: ^Terminal, row, col: int) -> (col_start, col_end: int, ok: bool) {
	if t == nil do return 0, 0, false
	link_id := terminal_cell_link_id(t, row, col)
	if link_id == 0 do return 0, 0, false

	col_start = col
	for col_start > 0 && terminal_cell_link_id(t, row, col_start - 1) == link_id {
		col_start -= 1
	}
	col_end = col
	for col_end < t.cols - 1 && terminal_cell_link_id(t, row, col_end + 1) == link_id {
		col_end += 1
	}
	return col_start, col_end, true
}

// OSC_7501_SUPPORTED_BODY: the reply body to OSC 7501 ; ? (osc_reply adds
// ESC ] and the query's terminator).
OSC_7501_SUPPORTED_BODY :: "7501;?1"

_terminal_on_osc :: proc(user_data: rawptr, osc_id: int, payload: string, terminator: string) -> bool {
	if user_data == nil do return false
	t := (^Terminal)(user_data)
	// xterm ctlseqs: OSC 0 sets the icon name and the window title, OSC 1
	// only the icon name, OSC 2 only the title.
	handled_builtin := false
	if osc_id == 0 || osc_id == 2 {
		t.title_len = extension.sanitize_copy(t.title_buf[:], payload)
		_outbox_emit_title(t, string(t.title_buf[:t.title_len]))
		handled_builtin = true
	}
	if osc_id == 0 || osc_id == 1 {
		t.icon_len = extension.sanitize_copy(t.icon_buf[:], payload)
		_outbox_emit_icon_name(t, string(t.icon_buf[:t.icon_len]))
		handled_builtin = true
	}
	// OSC 7501 ; ? asks whether the terminal takes program status reports:
	// agent TUIs (claude-code) only report once it says yes ("?" first).
	if osc_id == extension.OSC_PROGRAM_STATUS && len(payload) > 0 && payload[0] == '?' {
		buf: [32]u8
		resp := extension.osc_reply(buf[:], OSC_7501_SUPPORTED_BODY, terminator)
		return resp != nil && parser.parser_emit_response(&t.parser, resp)
	}
	if osc_id == extension.OSC_SURFACE_LAYER || osc_id == 7502 {
		return _terminal_handle_osc_surface(t, payload, terminator)
	}
	if osc_id == extension.OSC_PROGRAM_ICON {
		return _terminal_handle_osc_icon(t, payload, terminator)
	}
	if extension.registry_dispatch_osc(&t.extensions, osc_id, payload, user_data, terminator) do return true
	if _, _, is_color := extension.osc_dynamic_color(osc_id); is_color || extension.osc_color_is_palette(osc_id) {
		return extension.osc_color_handler(&t.colors, osc_id, payload, user_data, terminator)
	}
	if _terminal_events_osc(t, osc_id, payload, user_data, terminator) do return true
	if !handled_builtin do _outbox_emit_unknown(t, .OSC, osc_id, transmute([]u8)payload)
	return handled_builtin
}

@(private = "file")
_terminal_clear_icon :: proc(t: ^Terminal) {
	if t.icon_image_id == 0 do return
	if ks := terminal_kitty_state(t); ks != nil do extension.kitty_unpin(ks, t.icon_image_id)
	t.icon_image_id = 0
}

@(private = "file")
_terminal_handle_osc_icon :: proc(t: ^Terminal, payload: string, terminator: string) -> bool {
	cmd, ok := extension.osc_icon_parse(payload)
	if !ok do return false
	if cmd.is_probe {
		buf: [48]u8
		resp := extension.osc_reply(buf[:], extension.OSC_ICON_SUPPORTED_BODY, terminator)
		return resp != nil && parser.parser_emit_response(&t.parser, resp)
	}
	if cmd.op == .Clear {
		_terminal_clear_icon(t)
		return true
	}
	ks := terminal_kitty_state(t)
	if ks == nil do return false
	img := extension.kitty_graphics_get_image(rawptr(ks), cmd.image_id)
	if img == nil || !extension.kitty_dims_valid(img.width, img.height) {
		return false
	}
	if len(img.pixels) == 0 && len(img.animation.frames) == 0 {
		return false
	}
	if cmd.image_id != t.icon_image_id {
		if !extension.kitty_pin(ks, cmd.image_id) {
			if t.icon_image_id != 0 {
				extension.kitty_unpin(ks, t.icon_image_id)
				_ = extension.kitty_pin(ks, cmd.image_id)
			}
		} else if t.icon_image_id != 0 {
			extension.kitty_unpin(ks, t.icon_image_id)
		}
		t.icon_image_id = cmd.image_id
	}
	return true
}

// terminal_dynamic_color: the colour a program set with OSC 10/11/12, as
// 8-bit RGB; ok = false when none is set and the viewer's own is drawn.
terminal_dynamic_color :: proc(t: ^Terminal, which: extension.Dynamic_Color) -> (rgb: [3]u8, ok: bool) {
	if t == nil || which not_in t.colors.colors.set do return {}, false
	return t.colors.colors.rgb[which], true
}

// terminal_dynamic_color_f32: terminal_dynamic_color as an opaque RGBA colour.
terminal_dynamic_color_f32 :: proc(t: ^Terminal, which: extension.Dynamic_Color) -> (color: [4]f32, ok: bool) {
	rgb := terminal_dynamic_color(t, which) or_return
	return {f32(rgb[0]) / 255, f32(rgb[1]) / 255, f32(rgb[2]) / 255, 1}, true
}

// terminal_palette_color: palette entry i a program set with OSC 4; ok =
// false when it is unset and the theme's is drawn.
terminal_palette_color :: proc(t: ^Terminal, i: u8) -> (rgb: [3]u8, ok: bool) {
	if t == nil || !extension.palette_is_set(&t.colors.palette, i) do return {}, false
	return t.colors.palette.rgb[i], true
}

// terminal_set_theme gives the Terminal the theme its viewer draws: queries
// of colours no program set answer it (OSC 4/10/11/12, CSI ? 996 n). A
// change is a palette update (contour mode 2031): a program that set ?2031
// gets the theme's dark/light at once. false = the theme did not change.
terminal_set_theme :: proc(t: ^Terminal, theme: palette.Palette) -> bool {
	if t == nil || t.colors.theme == theme do return false
	t.colors.theme = theme
	t.parser.color_scheme_light = !palette.palette_is_dark(theme)
	if t.parser.color_scheme_reports do parser.parser_report_color_scheme(&t.parser)
	return true
}

// terminal_reverse_video: DECSCNM (?5) is set, so the screen is drawn with the
// default foreground and background swapped (xterm: the whole screen).
terminal_reverse_video :: proc(t: ^Terminal) -> bool {
	return t != nil && t.parser.reverse_video
}

_terminal_on_csi :: proc(user_data: rawptr, cmd: rune, params: []int) -> bool {
	if user_data == nil do return false
	t := (^Terminal)(user_data)
	return extension.registry_dispatch_csi(&t.extensions, cmd, params, user_data)
}

_terminal_on_apc :: proc(user_data: rawptr, payload: []u8) -> bool {
	if user_data == nil do return false
	t := (^Terminal)(user_data)
	if extension.registry_dispatch_apc(&t.extensions, payload, user_data) do return true
	_outbox_emit_unknown(t, .APC, 0, payload)
	return false
}

_terminal_on_dcs :: proc(user_data: rawptr, payload: []u8) -> bool {
	if user_data == nil do return false
	t := (^Terminal)(user_data)
	if extension.registry_dispatch_dcs(&t.extensions, payload, user_data) do return true
	_outbox_emit_unknown(t, .DCS, 0, payload)
	return false
}

_terminal_on_bell :: proc(user_data: rawptr) {
	if user_data == nil do return
	_outbox_emit_bell((^Terminal)(user_data))
}

_terminal_on_clear :: proc(user_data: rawptr, mode: int) {
	if user_data == nil do return
	t := (^Terminal)(user_data)
	scope: extension.Clear_Scope
	switch mode {
	case parser.CLEAR_SURFACES:
		terminal_surfaces_reset(t)
		return
	case parser.CLEAR_SCREEN:  scope = .Screen
	case parser.CLEAR_HISTORY: scope = .History
	case parser.CLEAR_ALL: // RIS
		scope = .All
		// xterm ReallyReset resets the ANSI colours, not the dynamic ones
		// (and DECSTR neither), and the shared sixel colour registers
		// (graphics.c reset_displayed_graphics).
		extension.osc_color_palette_reset_all(&t.colors)
		t.progress = {} // OSC 9;4 (BASELINE.md Decisions: RIS removes progress)
		_terminal_clear_icon(t)
		if ks := terminal_kitty_state(t); ks != nil do extension.sixel_registers_reset(&ks.sixel_registers)
	case: return
	}
	extension.registry_dispatch_clear(&t.extensions, scope, user_data)
	_outbox_emit_screen_mode(t, .Clear, false, mode)
	if t.on_clear != nil do t.on_clear(t.user_data, mode)
}

// _terminal_on_alt_screen swaps the visible buffer. Both grids share the same
// geometry, so the swap is O(1) and the parser's grid pointer stays valid.
_terminal_on_alt_screen :: proc(user_data: rawptr, enter: bool, mode: int) {
	if user_data == nil do return
	t := (^Terminal)(user_data)
	if !enter && !t.parser.in_alt_screen do return

	if !enter {
		terminal_surfaces_reset(t)
	}

	// When leaving alternate screen: clear its grid and alternate screen placements (mode 47 preserves)
	if !enter && mode != 47 {
		grid.grid_clear_all(&t.grid, &t.damage)
		extension.registry_dispatch_clear(&t.extensions, .All, rawptr(t))
	}

	t.grid, t.alt_grid = t.alt_grid, t.grid

	if enter && mode != 47 {
		grid.grid_clear_all(&t.grid, &t.damage)
	}

	t.parser.scroll_top = 0
	t.parser.scroll_bottom = max(0, t.rows - 1)
	t.parser.scroll_left = 0
	t.parser.scroll_right = max(0, t.cols - 1)
	damage.damage_mark_all(&t.damage, 1)
	_outbox_emit_screen_mode(t, .Alt_Screen, enter, 0)
	if t.on_alt_screen != nil do t.on_alt_screen(t.user_data, enter)
}

_terminal_on_scroll :: proc(user_data: rawptr, n: int, top, bottom: int) {
	if user_data == nil do return
	t := (^Terminal)(user_data)
	extension.registry_dispatch_scroll(&t.extensions, n, top, bottom, user_data)
}

terminal_destroy :: proc(t: ^Terminal) {
	if t == nil do return
	terminal_surfaces_destroy(t)
	_terminal_events_destroy(t)
	grid.grid_destroy(&t.grid)
	grid.grid_destroy(&t.alt_grid)
	damage.damage_destroy(&t.damage)
	damage.damage_destroy(&t.alt_damage)
	extension.registry_destroy(&t.extensions)
	extension.hyperlinks_destroy(&t.hyperlinks)
	parser.parser_destroy(&t.parser)
	egc.egc_pool_destroy(&t.egc_pool)
	t.rows = 0
	t.cols = 0
}

terminal_reset :: proc(t: ^Terminal) {
	if t == nil do return
	terminal_surfaces_reset(t)
	_terminal_clear_icon(t)
	grid.grid_clear_all(&t.grid, &t.damage)
	grid.grid_clear_history(&t.grid)
	egc.egc_pool_reset(&t.egc_pool)
	parser.parser_reset(&t.parser, t.rows, t.cols)
	extension.registry_dispatch_clear(&t.extensions, .All, rawptr(t))
}

terminal_advance_cursor_for_image :: proc(t: ^Terminal, cols, rows: int) {
	if t == nil do return
	p := &t.parser
	g := &t.grid
	d := &t.damage

	target_row := p.cursor.row + rows
	if target_row > p.scroll_bottom {
		overflow := target_row - p.scroll_bottom
		parser.parser_scroll_up(p, g, d, overflow)
		p.cursor.row = p.scroll_bottom
	} else {
		p.cursor.row = min(g.row_count - 1, target_row)
	}
	p.cursor.col = 0
	p.cursor.pending_wrap = false
}

// terminal_set_clock tells the engine the time (unix ms) of the bytes fed
// next, for what depends on it (a Kitty animation starts at it). The same
// bytes at the same clock give the same state.
terminal_set_clock :: proc(t: ^Terminal, now_ms: i64) {
	if t != nil do t.now_ms = now_ms
}

// terminal_set_media_loader gives the engine its way to bytes outside the
// stream (Kitty t=f, t=t, t=s); packages/vt_media has the POSIX one.
terminal_set_media_loader :: proc(t: ^Terminal, loader: extension.Media_Loader) {
	if t != nil do t.media = loader
}

terminal_feed_bytes :: proc(t: ^Terminal, data: []u8) {
	if t == nil || len(data) == 0 do return
	// One parse call per run of bytes for the same target; a retarget (OSC 7502
	// switch, surface created or closed) ends the run and the rest goes to the
	// target looked up afresh.
	rest := data
	for len(rest) > 0 {
		g, d, p := terminal_surface_parts(t, t.active_surface_id)
		rest = rest[parser.parser_parse_bytes(p, g, d, rest):]
	}
}

terminal_feed_string :: proc(t: ^Terminal, s: string) {
	terminal_feed_bytes(t, transmute([]u8)s)
}

terminal_resize :: proc(t: ^Terminal, new_rows, new_cols: int) {
	if t == nil || (new_rows == t.rows && new_cols == t.cols && t.grid.row_count == new_rows && t.grid.col_count == new_cols) do return
	old_cur_r := t.parser.cursor.row
	cmd_lines := _cmd_output_lines(t)
	t.rows = max(1, new_rows)
	t.cols = max(1, new_cols)
	t.root_cell_rect = {0, 0, t.cols, t.rows}
	t.root_norm_rect = {0, 0, 1, 1}
	disp := 0
	grid.grid_resize(&t.grid, &t.damage, t.rows, t.cols, &t.parser.cursor.row, &t.parser.cursor.col, &t.parser.cursor.pending_wrap, &disp)
	// Keep the hidden buffer in sync without letting its damage leak into the
	// visible one (its rows are marked on the next screen switch anyway). A
	// hidden main screen reflows with its cursor, the one ?1049h saved: leaving
	// the full-screen program puts it back on the same line.
	in_alt := t.parser.in_alt_screen
	main_saved := parser.parser_saved_cursor(&t.parser, false)
	hidden_disp := 0
	if in_alt {
		grid.grid_resize(&t.alt_grid, &t.alt_damage, t.rows, t.cols, &main_saved.row, &main_saved.col, nil, &hidden_disp)
	} else {
		grid.grid_resize(&t.alt_grid, &t.alt_damage, t.rows, t.cols, nil, nil, nil, &hidden_disp)
	}
	t.parser.cursor.row = clamp(t.parser.cursor.row, 0, t.rows - 1)
	t.parser.cursor.col = clamp(t.parser.cursor.col, 0, t.cols - 1)
	t.parser.scroll_top = clamp(t.parser.scroll_top, 0, t.rows - 1)
	t.parser.scroll_bottom = max(0, t.rows - 1)
	t.parser.scroll_left = clamp(t.parser.scroll_left, 0, t.cols - 1)
	t.parser.scroll_right = max(0, t.cols - 1)
	_cmd_output_relocate(t, cmd_lines)

	// Keep the main screen's saved cursor in sync with reflow displacement so
	// DECRC (\x1b8 / CSI u) restores accurately; the alternate screen does not reflow.
	if !in_alt do main_saved.row += t.parser.cursor.row - old_cur_r
	for &sc in t.parser.saved_cursors {
		sc.row = clamp(sc.row, 0, t.rows - 1)
		sc.col = clamp(sc.col, 0, t.cols - 1)
	}

	// Notify extensions of terminal resize and grid vertical displacement
	extension.registry_dispatch_resize(&t.extensions, t.rows, t.cols, disp, rawptr(t))
}

terminal_get_cell :: proc(t: ^Terminal, row, col: int) -> cell.Semantic_Cell {
	if t == nil do return cell.CELL_DEFAULT
	return grid.grid_get_cell(&t.grid, row, col)
}

terminal_get_direct_color :: proc(t: ^Terminal, row, col: int) -> cell.Direct_Color {
	if t == nil do return {}
	return grid.grid_get_direct_color(&t.grid, row, col)
}

terminal_get_row :: proc(t: ^Terminal, logical_row: int) -> ^grid.Row {
	if t == nil do return nil
	return grid.grid_get_row(&t.grid, logical_row)
}

terminal_physical_row :: proc(t: ^Terminal, logical_row: int) -> int {
	if t == nil do return 0
	return grid.grid_physical_row(&t.grid, logical_row)
}

terminal_consume_damage :: proc(t: ^Terminal) -> damage.Damage_Journal {
	if t == nil do return damage.Damage_Journal{has_damage = false}
	return damage.damage_consume(&t.damage)
}

terminal_get_egc_runes :: proc(t: ^Terminal, char_or_index: rune) -> []rune {
	if t == nil do return nil
	idx := int(char_or_index - egc.EGC_INDEX_BASE) if char_or_index >= egc.EGC_INDEX_BASE else int(char_or_index)
	return egc.egc_pool_get(&t.egc_pool, idx)
}

terminal_cursor_pos :: proc(t: ^Terminal) -> (row, col: int) {
	if t == nil do return 0, 0
	return t.parser.cursor.row, t.parser.cursor.col
}

terminal_cursor_style :: proc(t: ^Terminal) -> (shape: parser.Cursor_Shape, blinking, visible: bool) {
	if t == nil do return .Block, false, false
	return t.parser.cursor.shape, t.parser.cursor.blinking, t.parser.cursor.visible
}

terminal_cursor_direct_color :: proc(t: ^Terminal) -> cell.Direct_Color {
	if t == nil do return {}
	return t.parser.cursor.direct_color
}

terminal_cursor_active_bg :: proc(t: ^Terminal) -> u8 {
	if t == nil do return 0
	return t.parser.cursor.active_bg
}

terminal_cursor_active_fg :: proc(t: ^Terminal) -> u8 {
	if t == nil do return 0
	return t.parser.cursor.active_fg
}

terminal_title :: proc(t: ^Terminal) -> string {
	if t == nil do return ""
	return string(t.title_buf[:t.title_len])
}

// terminal_icon_name is the icon name OSC 0/1 set (xterm: shown for the
// iconified window); Term keeps it as state, no viewer shows it yet.
terminal_icon_name :: proc(t: ^Terminal) -> string {
	if t == nil do return ""
	return string(t.icon_buf[:t.icon_len])
}

// terminal_parser_at_ground reports that no escape sequence, control string or
// UTF-8 sequence is half-received, so a paint can be spliced into the stream.
terminal_parser_at_ground :: proc(t: ^Terminal) -> bool {
	if t == nil do return true
	return t.parser.state == .Ground && t.parser.utf8_state == 0
}

terminal_in_alt_screen :: proc(t: ^Terminal) -> bool {
	if t == nil do return false
	return t.parser.in_alt_screen
}

// terminal_kitty_keyboard_flags returns the active Kitty keyboard enhancement
// flags, which the input encoder must honour for this session.
terminal_kitty_keyboard_flags :: proc(t: ^Terminal) -> u8 {
	if t == nil do return 0
	return parser.parser_kitty_keyboard_flags(&t.parser)
}

terminal_sync_output :: proc(t: ^Terminal) -> bool {
	if t == nil do return false
	return t.parser.sync_output
}

terminal_cursor_key_mode :: proc(t: ^Terminal) -> bool {
	if t == nil do return false
	return t.parser.cursor_key_mode
}

terminal_origin_mode :: proc(t: ^Terminal) -> bool {
	if t == nil do return false
	return t.parser.origin_mode
}

terminal_autowrap :: proc(t: ^Terminal) -> bool {
	if t == nil do return true
	return t.parser.autowrap
}

terminal_history_count :: proc(t: ^Terminal) -> int {
	if t == nil do return 0
	return t.grid.history_count
}

terminal_clear_history :: proc(t: ^Terminal) {
	if t == nil do return
	grid.grid_clear_history(&t.grid)
}

// terminal_sample_bg: found with dc.has_bg is a direct colour, found without
// it is palette_idx (0 too: SGR 40, the default background never counts).
terminal_sample_bg :: proc(t: ^Terminal, scroll_offset: int = 0) -> (dc: cell.Direct_Color, palette_idx: u8, found: bool) {
	if t == nil || t.rows <= 0 || t.cols <= 0 do return {}, 0, false

	// Only sample background when in alternate screen buffer (e.g. Neovim, Vim, Nano, TUI apps).
	// When in standard shell buffer, preserve the uniform original terminal background
	// so CLI commands (video player, cat, scripts) never corrupt or hijack the pane card.
	if !t.parser.in_alt_screen do return {}, 0, false

	// A full-screen TUI paints every cell, so a sparse lattice majority vote
	// reliably recovers its background. A transient centered widget (e.g. pi's
	// green command-success card) only covers a minority of samples and can
	// never leak into the pane background.
	keys: [16]u32
	counts: [16]int
	total := 0
	color_count := 0

	row_pos := [4]int{0, max(1, t.rows / 3), max(1, 2 * t.rows / 3), t.rows - 1}
	col_pos := [4]int{0, max(1, t.cols / 3), max(1, 2 * t.cols / 3), t.cols - 1}

	for rr in row_pos {
		for cc in col_pos {
			row := terminal_get_row(t, rr - scroll_offset)
			if row == nil || cc >= len(row.cells) do continue
			total += 1

			cell_val := row.cells[cc]
			key: u32
			ok := false
			if .Has_Direct_Color in cell_val.flags && cc < len(row.direct_colors) && row.direct_colors[cc].has_bg {
				key = 0x01000000 | (u32(row.direct_colors[cc].bg[0]) << 16) | (u32(row.direct_colors[cc].bg[1]) << 8) | u32(row.direct_colors[cc].bg[2])
				ok = true
			} else if !cell.cell_bg_is_default(cell_val) {
				key = 0x02000000 | u32(cell_val.bg)
				ok = true
			}
			if !ok do continue

			idx := -1
			for i in 0..<color_count {
				if keys[i] == key {
					idx = i
					break
				}
			}
			if idx < 0 && color_count < len(keys) {
				idx = color_count
				keys[idx] = key
				color_count += 1
			}
			if idx >= 0 {
				counts[idx] += 1
			}
		}
	}

	// Require a clear majority (>= 60%) before adopting a colour as the pane background.
	for i in 0..<color_count {
		if total > 0 && counts[i] * 5 >= total * 3 {
			key := keys[i]
			if (key & 0xFF000000) == 0x01000000 {
				dc.bg = [3]u8{u8((key >> 16) & 0xFF), u8((key >> 8) & 0xFF), u8(key & 0xFF)}
				dc.has_bg = true
				return dc, 0, true
			}
			return {}, u8(key & 0xFF), true
		}
	}

	return {}, 0, false
}

terminal_set_session_id :: proc(t: ^Terminal, id: u32) {
	if t == nil do return
	t.session_id = id
	if ks := terminal_kitty_state(t); ks != nil do ks.session_id = id
}

terminal_register_osc :: proc(t: ^Terminal, osc_id: int, handler: extension.Osc_Handler_Proc, user_data: rawptr = nil) -> bool {
	if t == nil do return false
	return extension.registry_register_osc(&t.extensions, osc_id, handler, user_data)
}

terminal_register_extension :: proc(t: ^Terminal, ext: extension.Terminal_Extension) -> bool {
	if t == nil do return false
	ok := extension.registry_register_extension(&t.extensions, ext, rawptr(t))
	if ok {
		for i in 0..<t.extensions.ext_count {
			e := &t.extensions.extensions[i]
			if e.name == extension.KITTY_EXTENSION_NAME && e.user_data != nil {
				kstate := (^extension.Kitty_Extension)(e.user_data)
				kstate.session_id = t.session_id
				kstate.clock = &t.now_ms
				kstate.media = &t.media
				kstate.colors = &t.colors
				if kstate.screen_provider == nil {
					kstate.screen_provider = proc(term_ptr: rawptr) -> extension.Kitty_Screen {
						if term_ptr == nil do return .Primary
						term := (^Terminal)(term_ptr)
						return .Alternate if terminal_in_alt_screen(term) else .Primary
					}
				}
				if kstate.cursor_provider == nil {
					kstate.cursor_provider = proc(term_ptr: rawptr) -> (int, int) {
						if term_ptr == nil do return 0, 0
						term := (^Terminal)(term_ptr)
						return term.parser.cursor.row, term.parser.cursor.col
					}
				}
				if kstate.grid_size_provider == nil {
					kstate.grid_size_provider = proc(term_ptr: rawptr) -> (int, int) {
						if term_ptr == nil do return 0, 0
						term := (^Terminal)(term_ptr)
						return term.cols, term.rows
					}
				}
				if kstate.cell_size_provider == nil {
					kstate.cell_size_provider = proc(term_ptr: rawptr) -> (int, int) {
						if term_ptr == nil do return 19, 43
						term := (^Terminal)(term_ptr)
						return term.parser.cell_w if term.parser.cell_w > 0 else 19, term.parser.cell_h if term.parser.cell_h > 0 else 43
					}
				}
				if kstate.cursor_advancer == nil {
					kstate.cursor_advancer = proc(term_ptr: rawptr, cols, rows: int) {
						if term_ptr == nil do return
						term := (^Terminal)(term_ptr)
						terminal_advance_cursor_for_image(term, cols, rows)
					}
				}
				if kstate.sixel_modes == nil {
					kstate.sixel_modes = proc(term_ptr: rawptr) -> (bool, bool) {
						if term_ptr == nil do return false, false
						term := (^Terminal)(term_ptr)
						return term.parser.sixel_display_mode, term.parser.sixel_shared_colors
					}
				}
				if kstate.damage_notifier == nil {
					kstate.damage_notifier = proc(term_ptr: rawptr, start_row, row_count: int) {
						if term_ptr == nil do return
						term := (^Terminal)(term_ptr)
						for r := start_row; r < start_row + row_count && r < term.rows; r += 1 {
							if r >= 0 do damage.damage_mark_row(&term.damage, r, 1)
						}
					}
				}
				if kstate.responder == nil {
					kstate.responder = proc(term_ptr: rawptr, response: []u8) -> bool {
						return terminal_emit_response(term_ptr, response)
					}
				}
				break
			}
		}
	}
	return ok
}

terminal_emit_response :: proc(term_ptr: rawptr, data: []u8) -> bool {
	if term_ptr == nil do return false
	t := (^Terminal)(term_ptr)
	return parser.parser_emit_response(&t.parser, data)
}

terminal_emit_response_string :: proc(term_ptr: rawptr, s: string) -> bool {
	return terminal_emit_response(term_ptr, transmute([]u8)s)
}

terminal_drain_response :: proc(t: ^Terminal, out: []u8) -> int {
	if t == nil do return 0
	if n := parser.parser_drain_response(&t.parser, out); n > 0 do return n
	for i in 0 ..< len(t.surfaces) {
		if n := parser.parser_drain_response(&t.surfaces[i].parser, out); n > 0 do return n
	}
	return 0
}

// terminal_report_text_area queues the in-band resize report (?2048) for the
// main screen's text area; the caller sends it once the PTY has the new size.
terminal_report_text_area :: proc(t: ^Terminal) {
	if t == nil do return
	parser.parser_report_text_area(&t.parser, t.rows, t.cols)
}

terminal_set_cell_size :: proc(t: ^Terminal, cell_w, cell_h: int) {
	if t == nil do return
	t.parser.cell_w = cell_w
	t.parser.cell_h = cell_h
	for i in 0 ..< len(t.surfaces) {
		t.surfaces[i].parser.cell_w = cell_w
		t.surfaces[i].parser.cell_h = cell_h
	}
}

// terminal_cursor maps terminal state and active mouse tracking to a platform-neutral Mouse_Cursor.
terminal_cursor :: proc(
	t: ^Terminal,
	is_shift_held: bool = false,
	osc_pointer_shape: string = "",
) -> cursor.Mouse_Cursor {
	if len(osc_pointer_shape) > 0 {
		switch osc_pointer_shape {
		case "default":                                         return .Default
		case "pointer":                                         return .Pointer
		case "crosshair":                                       return .Crosshair
		case "col-resize", "ew-resize", "e-resize", "w-resize": return .Col_Resize
		case "row-resize", "ns-resize", "n-resize", "s-resize": return .Row_Resize
		case "move":                                            return .Move
		case "not-allowed":                                     return .Not_Allowed
		case "wait":                                            return .Wait
		case "text", "ibeam":                                   return .Text
		case:                                                   return .Default
		}
	}

	if t != nil && t.parser.mouse_mode != .None && !is_shift_held {
		return .Default
	}

	return .Text
}
