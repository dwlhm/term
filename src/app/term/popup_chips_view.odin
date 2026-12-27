package term

// Popup chips (chrome-on-demand 9c): the active tab's popups at the right end of the top bar.
// The identity pill and the toast come first; the chips get the width that is left.

import "core:strings"
import "core:unicode"
import "core:unicode/utf8"
import "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import core_terminal "../../../packages/vt"
import mux_feat "../../features/multiplexer"
import tabs_feat "../../features/tabs"

// More chips than a top bar has room for. Popups past it are only missing from the "+N" count.
POPUP_CHIPS_CAP :: 64

@(private = "file")
POPUP_CHIPS_MARGIN :: f32(8) // logical pixels: to the window's edge, and to the pill or toast

// Catppuccin Mocha accents.
@(private = "file", rodata)
POPUP_AVATAR_COLORS := [?]gui.Color {
	0xA6E3A1FF, // green
	0xFAB387FF, // peach
	0x89DCEBFF, // sky
	0xCBA6F7FF, // mauve
	0xF5C2E7FF, // pink
	0xF9E2AFFF, // yellow
}

// Popup_Chips_View must not move once filled: the chips' letters point into it, and their
// labels into the surfaces.
Popup_Chips_View :: struct {
	chips:   [POPUP_CHIPS_CAP]gui_widgets.Popup_Chip,
	targets: [POPUP_CHIPS_CAP]Overview_Target, // targets[i] is chips[i]'s
	letters: [POPUP_CHIPS_CAP][utf8.UTF_MAX]u8,
	count:   int,
}

// popup_chips_view fills v with the active tab's visible popups, in the Overview's order. What
// v held before does not matter.
popup_chips_view :: proc(v: ^Popup_Chips_View, tabs: ^tabs_feat.Tabs_Manager, mux: ^mux_feat.Multiplexer) {
	v.count = 0
	if tabs == nil || mux == nil do return
	_, tab := tabs_feat.tabs_manager_get_active(tabs)
	found := min(tab_popups(mux, tab, v.targets[:]), POPUP_CHIPS_CAP)
	focused := mux_feat.multiplexer_get_focused_pane(mux)
	for &target, i in v.targets[:found] {
		root := mux_feat.multiplexer_get_pane(mux, target.pane_id)
		label := popup_label(core_terminal.terminal_surface_find(&root.session.term, target.surface_id))
		v.chips[i] = {
			id           = _card_id(&target),
			letter       = _avatar_letter(&v.letters[i], label),
			label        = label,
			avatar_color = POPUP_AVATAR_COLORS[(target.pane_id + u32(target.surface_id)) % len(POPUP_AVATAR_COLORS)],
			open         = focused != nil && focused.session == root.session && focused.surface_id == target.surface_id,
		}
		// A minimized popup has no frame to show its status on.
		if pane := mux_feat.multiplexer_find_surface_pane(mux, root.session, target.surface_id); pane != nil && pane.is_minimized {
			#partial switch popup_status(root.session) {
			case .Failed:
				v.chips[i].status, v.chips[i].status_color = POPUP_FAILED_LABEL, PANE_FAILED
			case .Running:
				v.chips[i].running = true
			}
		}
	}
	v.count = found
}

@(private = "file")
_avatar_letter :: proc(buf: ^[utf8.UTF_MAX]u8, label: string) -> string {
	first, size := utf8.decode_rune(strings.trim_space(label))
	if size == 0 do return ""
	n: int
	buf^, n = utf8.encode_rune(unicode.to_upper(first))
	return string(buf[:n])
}

// popup_chips_room is where the row of chips ends and how wide it may be. toast_right is the
// right edge of the toast, 0 without one.
popup_chips_room :: proc(window_w: f32, pill: gui.Layout_Rect, toast_right: f32) -> (right_x, max_width: f32) {
	right_x = window_w - POPUP_CHIPS_MARGIN
	left_x := max(pill.x + pill.w, toast_right) + POPUP_CHIPS_MARGIN
	return right_x, max(0, right_x - left_x)
}

// popup_chips_sig hashes what the chips show, so that a change asks for a frame. Where they
// are follows the pill and the toast, which have hashes of their own.
popup_chips_sig :: proc(v: ^Popup_Chips_View) -> u64 {
	mix :: proc(p, v: u64) -> u64 { return (p ~ v) * 0x100000001B3 }
	p: u64 = 0xCBF29CE484222325
	for chip in v.chips[:v.count] {
		p = mix(p, chip.id)
		p = mix(p, u64(1 if chip.open else 0) | u64(1 if chip.running else 0) << 1 | u64(len(chip.status)) << 2)
		p = mix(p, u64(len(chip.label))) // keeps neighbouring labels apart
		for b in transmute([]u8)chip.label do p = mix(p, u64(b))
	}
	return p
}

// popup_chips_build draws the chips level with pill. clicked is the popup of the clicked chip,
// of kind None without a click.
popup_chips_build :: proc(
	ui: ^gui.Ui,
	v: ^Popup_Chips_View,
	window_w: f32,
	pill: gui.Layout_Rect,
	toast_right, opacity: f32,
) -> (clicked: Overview_Target, overflow_clicked: bool) {
	right_x, max_width := popup_chips_room(window_w, pill, toast_right)
	res := gui_widgets.popup_chips(ui, {
		right_x   = right_x,
		y         = pill.y + (pill.h - gui_widgets.POPUP_CHIPS_THEME_DEFAULT.height) / 2,
		max_width = max_width,
		chips     = v.chips[:v.count],
		opacity   = opacity,
	})
	if res.clicked {
		for chip, i in v.chips[:v.count] do if chip.id == res.clicked_id do clicked = v.targets[i]
	}
	return clicked, res.overflow_clicked
}
