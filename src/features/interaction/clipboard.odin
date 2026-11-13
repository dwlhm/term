package feature_interaction

// Dedicated Terminal Clipboard Synchronization, Selection Extraction & Paste Engine
// Part of Tier 2 Feature Composition Layer (src/features/interaction/*).
// Independent of windowing libraries (Zero SDL3/OS leaks).

import "base:runtime"
import "core:strings"

import session "../session"
import terminal_grid "../../core/terminal/grid"
import terminal "../../core/terminal"

Clipboard_Set_Text_Proc :: proc(text: string, user_data: rawptr) -> bool
Clipboard_Get_Text_Proc :: proc(allocator: runtime.Allocator, user_data: rawptr) -> (string, bool)
Clipboard_Has_Text_Proc :: proc(user_data: rawptr) -> bool

// Clipboard_Guard enforces security and size limits on remote OSC 52 operations.
Clipboard_Guard :: struct {
	allow_remote_write: bool, // When true, remote OSC 52 can set clipboard
	max_payload_bytes:  int,  // Maximum allowable payload bytes (prevents buffer spam / DOS)
}

DEFAULT_CLIPBOARD_GUARD := Clipboard_Guard{
	allow_remote_write = true,
	max_payload_bytes  = 1024 * 1024, // 1 MiB limit
}

// Clipboard_Bridge abstracts host platform clipboard facilities via pure procedure callbacks.
Clipboard_Bridge :: struct {
	user_data: rawptr,
	set_text:  Clipboard_Set_Text_Proc,
	get_text:  Clipboard_Get_Text_Proc,
	has_text:  Clipboard_Has_Text_Proc,
	guard:     Clipboard_Guard,
}

// clipboard_init binds host platform clipboard operations to the bridge.
clipboard_init :: proc(
	cb: ^Clipboard_Bridge,
	set_text: Clipboard_Set_Text_Proc = nil,
	get_text: Clipboard_Get_Text_Proc = nil,
	has_text: Clipboard_Has_Text_Proc = nil,
	user_data: rawptr = nil,
) {
	if cb == nil do return
	cb.set_text  = set_text
	cb.get_text  = get_text
	cb.has_text  = has_text
	cb.user_data = user_data
	cb.guard     = DEFAULT_CLIPBOARD_GUARD
}

// session_extract_selection extracts clean UTF-8 text from the grid selection.
// Decoupled from host OS facilities; reusable for drag & drop, text search, and headless tests.
session_extract_selection :: proc(sess: ^session.Terminal_Session, sel: Mouse_Selection, allocator: runtime.Allocator = context.temp_allocator, surface_id: u16 = 0) -> (string, bool) {
	if sess == nil do return "", false
	norm, ok := selection_normalize(sel)
	if !ok do return "", false

	g, _, _ := session.session_pane_parts(sess, surface_id)
	if g == nil do return "", false
	b := strings.builder_make(allocator)

	min_valid_row := -g.history_count
	max_valid_row := g.row_count - 1

	start_row := max(norm.start_row, min_valid_row)
	end_row   := min(norm.end_row, max_valid_row)
	if start_row > end_row do return "", false

	for r in start_row..=end_row {
		phy_r := terminal_grid.grid_physical_row(g, r)
		if phy_r >= len(g.rows) do continue
		row := &g.rows[phy_r]

		row_cells := len(row.cells)
		start_c, end_c, valid := selection_row_bounds(norm, r, row_cells)
		if !valid do continue

		// In stream mode, trim trailing empty cells on intermediate lines
		if norm.mode == .Stream && r < end_row {
			last_used := terminal.terminal_row_last_content_col(row)
			if last_used < start_c {
				strings.write_byte(&b, '\n')
				continue
			}
			end_c = min(end_c, last_used)
		}

		for c in start_c..=end_c {
			terminal.terminal_cell_append_utf8(&b, &sess.term.egc_pool, row.cells[c])
		}

		if r < end_row {
			strings.write_byte(&b, '\n')
		}
	}

	text := strings.to_string(b)
	return text, len(text) > 0
}

// clipboard_set_text sets UTF-8 text on the host clipboard via the bridge provider.
clipboard_set_text :: proc(cb: ^Clipboard_Bridge, text: string) -> bool {
	if cb == nil || cb.set_text == nil || len(text) == 0 do return false
	return cb.set_text(text, cb.user_data)
}

// clipboard_guard_check validates whether an incoming remote OSC 52 clipboard write is allowed.
clipboard_guard_check :: proc(guard: ^Clipboard_Guard, text: string) -> bool {
	if guard == nil do return true
	if !guard.allow_remote_write do return false
	if len(text) > guard.max_payload_bytes do return false
	return true
}

// clipboard_set_text_guarded safely updates host clipboard if permitted by the OSC 52 guard.
clipboard_set_text_guarded :: proc(cb: ^Clipboard_Bridge, text: string) -> bool {
	if cb == nil || len(text) == 0 do return false
	if !clipboard_guard_check(&cb.guard, text) do return false
	return clipboard_set_text(cb, text)
}

// clipboard_get_text retrieves UTF-8 text from the host clipboard via the bridge provider.
clipboard_get_text :: proc(cb: ^Clipboard_Bridge, allocator: runtime.Allocator = context.temp_allocator) -> (string, bool) {
	if cb == nil || cb.get_text == nil do return "", false
	if cb.has_text != nil && !cb.has_text(cb.user_data) do return "", false
	return cb.get_text(allocator, cb.user_data)
}

// clipboard_copy_selection extracts active selection and sends it to the host clipboard.
clipboard_copy_selection :: proc(cb: ^Clipboard_Bridge, sess: ^session.Terminal_Session, sel: Mouse_Selection, surface_id: u16 = 0) -> bool {
	if cb == nil do return false
	text, ok := session_extract_selection(sess, sel, context.temp_allocator, surface_id)
	if !ok do return false
	return clipboard_set_text(cb, text)
}

// paste_payload builds the byte stream written for a paste. With bracketed paste
// enabled it strips any embedded start/end markers from `text` (so clipboard text
// cannot terminate the paste early and run the rest as typed commands) and wraps
// the result in ESC[200~ … ESC[201~. Without bracketed paste the text passes
// through unchanged.
paste_payload :: proc(text: string, bracketed: bool, allocator: runtime.Allocator) -> string {
	if !bracketed do return text

	inner := text
	// Removal can recombine surrounding bytes into a fresh marker (e.g.
	// "\x1b[20" + "\x1b[201~" + "1~" collapses back into "\x1b[201~"), so repeat
	// until a pass makes no change.
	for {
		stripped := _strip_paste_markers(inner, allocator)
		if stripped == inner do break
		inner = stripped
	}

	b := strings.builder_make(allocator)
	strings.write_string(&b, "\x1b[200~")
	strings.write_string(&b, inner)
	strings.write_string(&b, "\x1b[201~")
	return strings.to_string(b)
}

// _strip_paste_markers removes every bracketed-paste start/end marker in a
// single left-to-right pass.
_strip_paste_markers :: proc(text: string, allocator: runtime.Allocator) -> string {
	b := strings.builder_make(allocator)
	i := 0
	n := len(text)
	for i < n {
		if _paste_marker_at(text, i) {
			i += 6
		} else {
			strings.write_byte(&b, text[i])
			i += 1
		}
	}
	return strings.to_string(b)
}

// _paste_marker_at reports whether the bracketed-paste start or end marker
// begins at byte i of text.
_paste_marker_at :: proc(text: string, i: int) -> bool {
	if i + 6 > len(text) do return false
	if text[i] != 0x1b || text[i+1] != '[' || text[i+2] != '2' || text[i+3] != '0' do return false
	if text[i+4] != '0' && text[i+4] != '1' do return false
	return text[i+5] == '~'
}

// clipboard_paste retrieves text from the host clipboard and streams it to the active pane.
clipboard_paste :: proc(cb: ^Clipboard_Bridge, sess: ^session.Terminal_Session, bracketed: bool = false, surface_id: u16 = 0) -> bool {
	if cb == nil || sess == nil do return false
	text, ok := clipboard_get_text(cb, context.temp_allocator)
	if !ok || len(text) == 0 do return false

	session.session_write_pane_string(sess, surface_id, paste_payload(text, bracketed, context.temp_allocator))
	return true
}
