package gui_tests

// Overview card grid: empty state, overflow and scrolling, picture layouts,
// every click target, keyboard use from the grid and the filter, focus, and
// zero allocations per frame.

import "core:mem"
import "core:testing"
import gui ".."
import w "../widgets"
import keymap "../../keymap"

// 1000 px wide with the default theme (padding 24, gap 20, min card 260):
// (952 + 20) / (260 + 20) = 3 columns of (952 - 40) / 3 = 304 px. A row is
// 236 px: a 212 px preview, a gap of 9 and a 15 px line of 12 px text.
@(private = "file")
WIN_W :: f32(1000)
@(private = "file")
WIN_H :: f32(700)
@(private = "file")
COLS :: 3
@(private = "file")
CARD_W :: f32(304)
@(private = "file")
PREVIEW_H :: f32(212)
@(private = "file")
ROW_PITCH :: f32(236 + 22)

@(private = "file")
Harness :: struct {
	km:       keymap.Keymap,
	ui:       gui.Ui,
	carets:   gui.Text_Carets_Measure,
	filter:   [dynamic]u8,
	cards:    [32]w.Overview_Card,
	selected: int,
	props:    w.Overview_Props,
	width:    f32,
	height:   f32,
	res:      w.Overview_Result,
}

@(private = "file")
measure :: proc(user: rawptr, text: string, size: f32) -> [2]f32 {
	runes := 0
	for _ in text do runes += 1
	return {f32(runes) * 8, size * 1.25}
}

@(private = "file")
TITLES := [32]string {
	"card-00", "card-01", "card-02", "card-03", "card-04", "card-05", "card-06", "card-07",
	"card-08", "card-09", "card-10", "card-11", "card-12", "card-13", "card-14", "card-15",
	"card-16", "card-17", "card-18", "card-19", "card-20", "card-21", "card-22", "card-23",
	"card-24", "card-25", "card-26", "card-27", "card-28", "card-29", "card-30", "card-31",
}

@(private = "file")
harness_init :: proc(t: ^testing.T, h: ^Harness, count: int, with_filter := false) {
	testing.expect_value(t, keymap.keymap_init(&h.km), mem.Allocator_Error.None)
	gui.commands_register(&h.km)
	w.text_commands_register(&h.km)
	layers := [?]keymap.Layer {
		{source = .Default, name = "gui focus", bindings = gui.FOCUS_KEYS},
		{source = .Default, name = "gui text", bindings = w.text_keys(.Mac)},
	}
	testing.expect_value(t, len(keymap.keymap_build(&h.km, .Mac, layers[:])), 0)

	h.carets = {measure = measure}
	cfg := gui.DEFAULT_CONFIG
	cfg.measure_text = measure
	cfg.text_carets, cfg.text_carets_user = gui.text_carets_from_measure(&h.carets)
	cfg.keymap = &h.km
	testing.expect_value(t, gui.init(&h.ui, cfg), nil)

	for &c, i in h.cards do c = {id = u64(100 + i), title = TITLES[i]}
	h.width, h.height = WIN_W, WIN_H
	h.props.cards = h.cards[:count]
	h.props.selected = &h.selected
	if with_filter do h.props.filter = &h.filter
	gui.input_mouse_move(&h.ui, -1, -1)
}

@(private = "file")
harness_destroy :: proc(t: ^testing.T, h: ^Harness, loc := #caller_location) {
	for e in gui.errors_take(&h.ui) do testing.expectf(t, false, "gui error: %s", e, loc = loc)
	testing.expect(t, !gui.cmd_overflow(&h.ui), "commands dropped", loc = loc)
	delete(h.filter)
	gui.destroy(&h.ui)
	keymap.keymap_destroy(&h.km)
}

@(private = "file")
frame :: proc(h: ^Harness) -> w.Overview_Result {
	gui.frame_begin(&h.ui, h.width, h.height, 0)
	h.res = w.overview(&h.ui, h.props)
	gui.frame_end(&h.ui)
	return h.res
}

// settle builds frames until gui asks for no more, as a host's loop would.
@(private = "file")
settle :: proc(t: ^testing.T, h: ^Harness, loc := #caller_location) {
	for _ in 0 ..< 10 {
		frame(h)
		if !gui.wants_frame(&h.ui, 0) do return
	}
	testing.expect(t, false, "overview never stops asking for frames", loc = loc)
}

@(private = "file")
key :: proc(h: ^Harness, k: keymap.Key, repeat := false) -> w.Overview_Result {
	gui.input_key(&h.ui, k, true, {}, repeat)
	gui.input_key(&h.ui, k, false, {})
	return frame(h)
}

@(private = "file")
click :: proc(h: ^Harness, p: [2]f32) -> w.Overview_Result {
	gui.input_mouse_move(&h.ui, p.x, p.y)
	frame(h)
	gui.input_mouse_button(&h.ui, true)
	frame(h)
	gui.input_mouse_button(&h.ui, false)
	return frame(h)
}

@(private = "file")
center :: proc(r: gui.Layout_Rect) -> [2]f32 {return {r.x + r.w / 2, r.y + r.h / 2}}

@(private = "file")
text_rect :: proc(ui: ^gui.Ui, s: string) -> (gui.Layout_Rect, bool) {
	for c in gui.commands(ui) do if c.kind == .Text && c.text == s do return c.rect, true
	return {}, false
}

@(private = "file")
click_text :: proc(t: ^testing.T, h: ^Harness, s: string, loc := #caller_location) -> w.Overview_Result {
	r, ok := text_rect(&h.ui, s)
	testing.expectf(t, ok, "%q is not on screen", s, loc = loc)
	return click(h, center(r))
}

// card_rect finds a card's preview by its shadow: they come in index order.
@(private = "file")
card_rect :: proc(ui: ^gui.Ui, nth: int) -> (r: gui.Layout_Rect, ok: bool) {
	i := 0
	for c in gui.commands(ui) {
		if c.kind != .Shadow || c.rect.w != CARD_W do continue
		if i == nth do return c.rect, true
		i += 1
	}
	return
}

@(private = "file")
count_kind :: proc(ui: ^gui.Ui, kind: gui.Cmd_Kind) -> (n: int) {
	for c in gui.commands(ui) do if c.kind == kind do n += 1
	return
}

// box_behind is the last filled box under the middle of a text.
@(private = "file")
box_behind :: proc(t: ^testing.T, ui: ^gui.Ui, s: string, loc := #caller_location) -> (found: gui.Cmd) {
	r, ok := text_rect(ui, s)
	testing.expectf(t, ok, "%q is not on screen", s, loc = loc)
	p := center(r)
	for c in gui.commands(ui) {
		if c.kind == .Text && c.text == s do return
		inside := p.x >= c.rect.x && p.x < c.rect.x + c.rect.w && p.y >= c.rect.y && p.y < c.rect.y + c.rect.h
		if c.kind == .Rect && inside do found = c
	}
	return
}

@(private = "file")
border_of :: proc(ui: ^gui.Ui, r: gui.Layout_Rect) -> (cmd: gui.Cmd, ok: bool) {
	for c in gui.commands(ui) do if c.kind == .Border && c.rect == r do return c, true
	return
}

@(private = "file")
shadow_of :: proc(ui: ^gui.Ui, r: gui.Layout_Rect) -> gui.Shadow {
	for c in gui.commands(ui) do if c.kind == .Shadow && c.rect == r do return c.shadow
	return {}
}

@(private = "file")
expect_no_action :: proc(t: ^testing.T, r: w.Overview_Result, loc := #caller_location) {
	testing.expect_value(t, r, w.Overview_Result{breadcrumb_clicked = -1}, loc)
}

@(test)
overview_empty_grid_covers_the_window :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h, 0)
	defer harness_destroy(t, &h)
	h.props.empty_title = "Nothing here"
	settle(t, &h)
	expect_no_action(t, h.res)

	cmds := gui.commands(&h.ui)
	testing.expect_value(t, cmds[0].kind, gui.Cmd_Kind.Rect)
	testing.expect_value(t, cmds[0].rect, gui.Layout_Rect{0, 0, WIN_W, WIN_H})
	testing.expect_value(t, cmds[0].color, w.OVERVIEW_THEME_DEFAULT.backdrop_bg)
	testing.expect(t, gui.modal_active(&h.ui), "backdrop is modal")
	r, ok := text_rect(&h.ui, "Nothing here")
	testing.expect(t, ok, "empty title is drawn")
	testing.expect(t, abs(center(r).x - WIN_W / 2) <= 1, "empty title is centred")

	// Keys have no card to act on, and no primary button to press.
	expect_no_action(t, key(&h, keymap.K_DOWN))
	expect_no_action(t, key(&h, keymap.K_ENTER))
	testing.expect_value(t, h.selected, -1)
}

@(test)
overview_empty_filter_button :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h, 0, with_filter = true)
	defer harness_destroy(t, &h)
	append(&h.filter, "zzz")
	h.props.empty_title = "No matches"
	h.props.empty_primary = {"Search all", "ret"}
	h.props.esc = {"Clear filter", "esc"}
	settle(t, &h)

	r := click_text(t, &h, "Search all")
	testing.expect(t, r.empty_primary_clicked && !r.esc_pressed, "primary click")
	r = click_text(t, &h, "ret")
	testing.expect(t, r.empty_primary_clicked, "its keycap is part of it")
	r = click_text(t, &h, "Clear filter")
	testing.expect(t, r.esc_pressed && !r.empty_primary_clicked, "esc bar")
	r = key(&h, keymap.K_ENTER)
	testing.expect(t, r.empty_primary_clicked && !r.activated, "Enter presses the primary button")
}

@(test)
overview_overflow_scrolls_clips_and_builds_visible_rows_only :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h, 32)
	defer harness_destroy(t, &h)
	settle(t, &h)

	testing.expect(t, count_kind(&h.ui, .Clip_Push) > 0, "grid clips")
	first, ok := card_rect(&h.ui, 0)
	testing.expect(t, ok, "first card")
	testing.expect_value(t, first, gui.Layout_Rect{24, 24, CARD_W, PREVIEW_H})
	second, _ := card_rect(&h.ui, 1)
	testing.expect_value(t, second.x, 24 + CARD_W + 20)
	fourth, _ := card_rect(&h.ui, COLS)
	testing.expect_value(t, fourth, gui.Layout_Rect{24, 24 + ROW_PITCH, CARD_W, PREVIEW_H})
	_, shown := text_rect(&h.ui, "card-31")
	testing.expect(t, !shown, "last card is not built at the top")

	// The wheel scrolls, and the end stops with the last card fully in view.
	gui.input_mouse_move(&h.ui, 100, 100)
	gui.input_scroll(&h.ui, 0, 100)
	settle(t, &h)
	moved, _ := card_rect(&h.ui, 0)
	testing.expect_value(t, moved.y, first.y - 100)
	gui.input_scroll(&h.ui, 0, 1e6)
	settle(t, &h)
	last, found := text_rect(&h.ui, "card-31")
	testing.expect(t, found && last.y + last.h <= WIN_H, "last card is reachable")
	_, shown = text_rect(&h.ui, "card-00")
	testing.expect(t, !shown, "first card is not built at the end")

	// A narrow window falls back to one column no wider than the window.
	h.width = 200
	settle(t, &h)
	for c in gui.commands(&h.ui) do if c.kind == .Shadow do testing.expect_value(t, c.rect.w, 200 - 48)
}

@(test)
overview_selection_scrolls_into_view :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h, 32)
	defer harness_destroy(t, &h)
	h.selected = 31
	settle(t, &h)
	r, ok := text_rect(&h.ui, "card-31")
	testing.expect(t, ok && r.y >= 0 && r.y + r.h <= WIN_H, "a selection made by the host is in view")
	for _ in 0 ..< 11 do key(&h, keymap.K_UP)
	settle(t, &h)
	testing.expect_value(t, h.selected, 1)
	r, ok = text_rect(&h.ui, "card-01")
	testing.expect(t, ok && r.y >= 0 && r.y + r.h <= WIN_H, "arrow keys keep the selection in view")
}

@(test)
overview_card_pictures :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h, 4)
	defer harness_destroy(t, &h)
	uv := [4]f32{0, 0, 1, 1}
	images := [4]gui.Image_Ref{{1, 1, uv}, {2, 1, uv}, {3, 1, uv}, {4, 1, uv}}
	h.cards[0].subtitle = "text only"
	h.cards[0].meta = "meta line"
	h.cards[0].status_text = "busy"
	h.cards[0].status_color = 0x00FF00FF
	h.cards[1].images, h.cards[1].image_count = images, 1
	h.cards[2].images, h.cards[2].image_count = images, 4
	h.cards[3].images, h.cards[3].image_count = images, 99 // clamped to the four there are
	h.cards[3].is_action_card = true // and an action card shows none
	settle(t, &h)

	pictures: [8]gui.Cmd
	n := 0
	for c in gui.commands(&h.ui) {
		if c.kind != .Image do continue
		if n < len(pictures) do pictures[n] = c
		n += 1
	}
	testing.expect_value(t, n, 1 + 4)
	single := pictures[0].rect
	testing.expect_value(t, pictures[0].image, images[0])
	second, _ := card_rect(&h.ui, 1)
	testing.expect_value(t, single, second) // the picture fills the preview
	testing.expect_value(t, pictures[0].radius, 10)

	// Tiles: inset 8, gap 5, radius 6.
	third, _ := card_rect(&h.ui, 2)
	mosaic := pictures[1:5]
	for c, i in mosaic {
		testing.expect_value(t, c.image.key, u64(i + 1))
		testing.expect_value(t, c.radius, 6)
	}
	testing.expect(t, mosaic[0].rect.x == third.x + 8 && mosaic[0].rect.y == third.y + 8, "tiles are inset")
	testing.expect(t, abs(mosaic[1].rect.x - mosaic[0].rect.x - mosaic[0].rect.w - 5) <= 1, "gap between tiles")
	testing.expect(t, abs(mosaic[3].rect.x + mosaic[3].rect.w - (third.x + third.w - 8)) <= 1, "to the right inset")
	testing.expect(t, abs(mosaic[3].rect.y + mosaic[3].rect.h - (third.y + third.h - 8)) <= 1, "to the bottom inset")
	testing.expect(t, mosaic[0].rect.y == mosaic[1].rect.y && mosaic[1].rect.x > mosaic[0].rect.x, "tiles 1, 2 share a row")
	testing.expect(t, mosaic[2].rect.x == mosaic[0].rect.x && mosaic[2].rect.y > mosaic[0].rect.y, "tile 3 starts row two")

	for s in ([?]string{"card-00", "text only", "meta line", "busy", "card-01", "card-02", "card-03"}) {
		_, ok := text_rect(&h.ui, s)
		testing.expectf(t, ok, "%q is drawn", s)
	}
	card, _ := card_rect(&h.ui, 0)
	pill := box_behind(t, &h.ui, "busy")
	testing.expect_value(t, pill.rect.h, 20)
	testing.expect_value(t, pill.rect.x - card.x, 10)
	testing.expect_value(t, card.y + card.h - pill.rect.y - pill.rect.h, 10)
	dots := 0
	for c in gui.commands(&h.ui) do if c.kind == .Rect && c.color == 0x00FF00FF && c.rect.w == 7 && c.rect.h == 7 do dots += 1
	testing.expect_value(t, dots, 1)

	// The label is centred below the preview, outside of it.
	title, _ := text_rect(&h.ui, "card-00")
	testing.expect(t, abs(center(title).x - center(card).x) <= 1, "label is centred")
	testing.expect_value(t, title.y, card.y + card.h + 9)

	// An action card is an outline with a plus, no box and no shadow.
	action, _ := text_rect(&h.ui, "card-03")
	outline, found := border_of(&h.ui, {24, 24 + ROW_PITCH, CARD_W, PREVIEW_H})
	testing.expect(t, found && outline.border_width == 1.5, "outline")
	testing.expect(t, abs(center(action).x - center(outline.rect).x) <= 1, "its label is centred below")
	_, found = card_rect(&h.ui, 3)
	testing.expect(t, !found, "no shadow")
	plus := 0
	for c in gui.commands(&h.ui) {
		cross := c.rect.w == 16 && c.rect.h == 2 || c.rect.w == 2 && c.rect.h == 16
		if c.kind == .Rect && cross && center(c.rect) == center(outline.rect) do plus += 1
	}
	testing.expect_value(t, plus, 2)
}

// The bevel must end up on top of whatever fills the box.
@(test)
overview_bevels :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h, 4)
	defer harness_destroy(t, &h)
	hints := [?]w.Overview_Hint{{"Open", "ret"}}
	h.props.hints = hints[:]
	h.cards[0].status_text = "busy"
	h.cards[0].closable = true
	h.cards[1].images[0], h.cards[1].image_count = {1, 1, {0, 0, 1, 1}}, 1
	h.cards[3].is_action_card = true
	h.selected = -1
	settle(t, &h)
	theme := w.OVERVIEW_THEME_DEFAULT

	expect_bevel :: proc(t: ^testing.T, c: gui.Cmd, top, bottom: gui.Color, loc := #caller_location) {
		testing.expect_value(t, c.top_highlight, top, loc)
		testing.expect_value(t, c.bottom_shade, bottom, loc)
	}
	// bevel_of adds up the bevels on r that no picture covers.
	bevel_of :: proc(ui: ^gui.Ui, r: gui.Layout_Rect) -> (found: gui.Cmd, n: int) {
		for c in gui.commands(ui) {
			if c.rect != r do continue
			if c.kind == .Image do found, n = {}, 0
			if c.kind == .Rect && (c.top_highlight != 0 || c.bottom_shade != 0) do found, n = c, n + 1
		}
		return
	}

	plain, _ := card_rect(&h.ui, 0)
	pictured, _ := card_rect(&h.ui, 1)
	for r in ([?]gui.Layout_Rect{plain, pictured}) {
		c, n := bevel_of(&h.ui, r)
		testing.expect_value(t, n, 1)
		testing.expect_value(t, c.radius, theme.card_radius)
		expect_bevel(t, c, theme.card_top_highlight, theme.card_bottom_shade)
	}
	action, found := border_of(&h.ui, {24, 24 + ROW_PITCH, CARD_W, PREVIEW_H})
	testing.expect(t, found, "action card")
	_, n := bevel_of(&h.ui, action.rect)
	testing.expect_value(t, n, 0) // an outline has no box to bevel

	expect_bevel(t, box_behind(t, &h.ui, "busy"), theme.status_top_highlight, 0)
	expect_bevel(t, box_behind(t, &h.ui, "Open"), theme.pill_top_highlight, theme.pill_bottom_shade)
	expect_bevel(t, box_behind(t, &h.ui, "ret"), theme.keycap_top_highlight, theme.keycap_bottom_shade)

	// A lit picture has its opaque border instead, and its buttons show.
	h.selected = 1
	settle(t, &h)
	_, n = bevel_of(&h.ui, pictured)
	testing.expect_value(t, n, 0)
	h.selected = 0
	settle(t, &h)
	expect_bevel(t, box_behind(t, &h.ui, "×"), theme.button_top_highlight, 0)
}

@(test)
overview_tinted_previews_and_badges :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h, 3)
	defer harness_destroy(t, &h)
	uv := [4]f32{0, 0, 1, 1}
	TINT :: gui.Color(0x94E2D524)
	BADGE :: gui.Color(0x94E2D5FF)
	// One picture is still a tile; a tile may have no picture.
	h.cards[0] = {id = 100, title = "API", title_in_badge = true, badge_color = BADGE, caption = "1 thing", preview_tint = TINT, image_count = 1}
	h.cards[0].images[0] = {1, 1, uv}
	h.cards[1] = {id = 101, title = "WEB", title_in_badge = true, badge_color = BADGE, preview_tint = TINT, image_count = 2}
	h.cards[2] = {id = 102, title = "tab", badge = "GRP", badge_color = BADGE, caption = "aside"}
	h.selected = -1
	settle(t, &h)

	// A badge is 18 px high, so the label is, too.
	PREVIEW :: f32(236 - 9 - 18)
	first := gui.Layout_Rect{24, 24, CARD_W, PREVIEW}
	second := first
	second.x += CARD_W + 20
	tinted, tiles := 0, 0
	for c in gui.commands(&h.ui) {
		if c.kind != .Rect do continue
		if c.color == TINT && (c.rect == first || c.rect == second) do tinted += 1
		if c.radius == 6 && c.color == w.OVERVIEW_THEME_DEFAULT.tile_bg do tiles += 1
	}
	testing.expect_value(t, tinted, 2)
	testing.expect_value(t, tiles, 1 + 2)
	for c in gui.commands(&h.ui) do if c.kind == .Image do testing.expect_value(t, c.rect, gui.Layout_Rect{32, 32, CARD_W - 16, PREVIEW - 16})

	for name in ([?]string{"API", "WEB", "GRP"}) {
		badge := box_behind(t, &h.ui, name)
		testing.expect(t, badge.color == BADGE && badge.rect.h == 18 && badge.radius == 5, name)
	}
	badge := box_behind(t, &h.ui, "API").rect
	caption, _ := text_rect(&h.ui, "1 thing")
	testing.expect(t, abs(caption.x - badge.x - badge.w - 7) <= 1, "caption follows the badge")
	testing.expect(t, badge.y >= first.y + first.h + 9, "the badge is below the preview")
	middle := (badge.x + caption.x + caption.w) / 2
	testing.expect(t, abs(middle - center(first).x) <= 1, "badge and caption are centred together")
}

// A picture of another shape than its preview is cut, not stretched.
@(test)
overview_crops_pictures_from_the_top_left :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h, 3)
	defer harness_destroy(t, &h)
	shape := CARD_W / PREVIEW_H
	aspects := [3]f32{2 * shape, shape / 2, 0}
	want := [3][4]f32{{0, 0, 0.5, 1}, {0, 0, 1, 0.5}, {0, 0, 1, 1}}
	for aspect, i in aspects {
		h.cards[i].images[0] = {u64(i + 1), 1, {0, 0, 1, 1}}
		h.cards[i].image_aspects[0] = aspect
		h.cards[i].image_count = 1
	}
	settle(t, &h)
	n := 0
	for c in gui.commands(&h.ui) {
		if c.kind != .Image do continue
		for v, i in c.image.uv do testing.expectf(t, abs(v - want[n][i]) < 1e-4, "picture %d: uv %v, want %v", n, c.image.uv, want[n])
		n += 1
	}
	testing.expect_value(t, n, 3)
}

// The filter: a 400 x 30 capsule in the middle, 6 below the inset and 16 above the cards.
@(test)
overview_filter_and_inset_geometry :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h, 3, with_filter = true)
	defer harness_destroy(t, &h)
	h.props.top_inset = 52
	h.props.filter_placeholder = "Filter"
	settle(t, &h)

	testing.expect_value(t, gui.commands(&h.ui)[0].rect, gui.Layout_Rect{0, 52, WIN_W, WIN_H - 52})
	testing.expect(t, !gui.pointer_over_ui(&h.ui, {500, 51}) && gui.pointer_over_ui(&h.ui, {500, 52}), "the inset is the host's")
	capsule := box_behind(t, &h.ui, "Filter")
	testing.expect_value(t, capsule.rect, gui.Layout_Rect{300, 58, 400, 30})
	testing.expect_value(t, capsule.radius, 15)
	testing.expect_value(t, shadow_of(&h.ui, capsule.rect), w.OVERVIEW_THEME_DEFAULT.field_shadow)
	hint, _ := text_rect(&h.ui, "Filter")
	testing.expect_value(t, hint.x, 300 + 33)
	border, _ := border_of(&h.ui, capsule.rect)
	testing.expect(t, border.border_width == 1 && border.color == w.OVERVIEW_THEME_DEFAULT.field_border, "quiet while empty")
	card, _ := card_rect(&h.ui, 0)
	testing.expect_value(t, card.y, 58 + 30 + 16)

	gui.input_text(&h.ui, "x")
	settle(t, &h)
	border, _ = border_of(&h.ui, capsule.rect)
	testing.expect_value(t, border.color, w.OVERVIEW_THEME_DEFAULT.card_selected_border)

	// More than the window is not an error, and a narrow window narrows the field.
	h.props.top_inset = WIN_H + 1
	settle(t, &h)
	h.props.top_inset, h.width = -5, 300
	settle(t, &h)
	testing.expect_value(t, gui.commands(&h.ui)[0].rect, gui.Layout_Rect{0, 0, 300, WIN_H})
	_, ok := border_of(&h.ui, {24, 6, 300 - 48, 30})
	testing.expect(t, ok, "the field keeps the padding")
}

// The design's grid: 4 columns at 1200, and 5 of the smaller popup cards.
@(test)
overview_columns_at_the_design_width :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h, 5)
	defer harness_destroy(t, &h)
	h.width = 1200
	last_x :: proc(h: ^Harness, y: f32) -> (right: f32, count: int) {
		for c in gui.commands(&h.ui) do if c.kind == .Border && c.rect.y == y && c.rect.h > 100 do right, count = c.rect.x + c.rect.w, count + 1
		return
	}
	settle(t, &h)
	right, count := last_x(&h, 24)
	testing.expect(t, right == 1200 - 24 && count == 4, "4 columns to the right padding")
	h.props.theme = w.OVERVIEW_THEME_DEFAULT
	h.props.theme.card_min_w, h.props.theme.row_h = 200, 196
	settle(t, &h)
	right, count = last_x(&h, 24)
	testing.expect(t, right == 1200 - 24 && count == 5, "5 columns to the right padding")
}

@(test)
overview_card_clicks_report_one_action_each :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h, 6)
	defer harness_destroy(t, &h)
	h.cards[1].closable = true
	h.cards[1].has_menu = true
	h.cards[1].sub_label = "3 items"
	settle(t, &h)

	want := w.Overview_Result{breadcrumb_clicked = -1, activated = true, activated_id = 104, activated_index = 4}
	testing.expect_value(t, click_text(t, &h, "card-04"), want)
	testing.expect_value(t, h.selected, 4)

	want = {breadcrumb_clicked = -1, sub_clicked = true, sub_id = 101}
	testing.expect_value(t, click_text(t, &h, "3 items"), want)

	_, ok := text_rect(&h.ui, "×")
	testing.expect(t, ok, "close shows while the pointer is on its card")
	card, _ := card_rect(&h.ui, 1)
	close, _ := text_rect(&h.ui, "×")
	button := box_behind(t, &h.ui, "×").rect
	testing.expect_value(t, button, gui.Layout_Rect{card.x + card.w - 6 - 22, card.y + 6, 22, 22})
	want ={breadcrumb_clicked = -1, closed = true, closed_id = 101}
	testing.expect_value(t, click(&h, center(close)), want)
	_, ok = text_rect(&h.ui, "×")
	testing.expect(t, ok, "close stays while the pointer is on it")

	// The menu button is left of close, one button and its gap away.
	want = {breadcrumb_clicked = -1, menu_clicked = true, menu_id = 101}
	testing.expect_value(t, click(&h, center(close) - {22 + 4, 0}), want)
	testing.expect_value(t, h.selected, 4)

	gui.input_mouse_move(&h.ui, -1, -1)
	settle(t, &h)
	_, ok = text_rect(&h.ui, "×")
	testing.expect(t, !ok, "close hides when the pointer leaves")
	h.selected = 1
	settle(t, &h)
	_, ok = text_rect(&h.ui, "×")
	testing.expect(t, ok, "the selected card shows its buttons")
	h.selected = 4
	settle(t, &h)

	// Move, press and release before any frame shows the button: still close.
	p := center(close)
	gui.input_mouse_move(&h.ui, p.x, p.y)
	gui.input_mouse_button(&h.ui, true)
	gui.input_mouse_button(&h.ui, false)
	r := frame(&h)
	testing.expect(t, r.closed && !r.activated, "a fast click on close does not open the card")

	// A press that slides off the card is not a click.
	p = center(card)
	gui.input_mouse_move(&h.ui, p.x, p.y)
	gui.input_mouse_button(&h.ui, true)
	frame(&h)
	gui.input_mouse_move(&h.ui, 2, 2)
	gui.input_mouse_button(&h.ui, false)
	expect_no_action(t, frame(&h))
}

@(test)
overview_breadcrumbs_and_footer :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h, 32)
	defer harness_destroy(t, &h)
	crumbs := [?]w.Overview_Crumb{{"HOME", 0xF5C2E7FF}, {label = "Projects"}}
	hints := [?]w.Overview_Hint{{"Open", "ret"}, {"More", "k"}, {"Keyless", ""}}
	h.props.breadcrumbs = crumbs[:]
	h.props.hints = hints[:2]
	h.props.esc = {"Back to Home", "esc"}
	settle(t, &h)

	// Every bar is 30 high and 8 from its corner.
	trail := box_behind(t, &h.ui, "Projects").rect
	testing.expect(t, trail.x == 8 && trail.y == WIN_H - 8 - 30 && trail.h == 30, "breadcrumbs at the bottom left")
	home := box_behind(t, &h.ui, "HOME")
	testing.expect(t, home.color == 0xF5C2E7FF && home.rect.h == 16 && home.rect.x == trail.x + 8, "badge crumb")
	esc := box_behind(t, &h.ui, "Back to Home").rect
	testing.expect(t, esc.x + esc.w == WIN_W - 8 && esc.y == WIN_H - 8 - 30 && esc.h == 30, "esc at the bottom right")
	open := box_behind(t, &h.ui, "Open").rect
	testing.expect_value(t, open.x + open.w, esc.x - 8)
	testing.expect_value(t, shadow_of(&h.ui, open), w.OVERVIEW_THEME_DEFAULT.bar_shadow)
	keycap := box_behind(t, &h.ui, "k")
	testing.expect(t, keycap.rect.w == 20 && keycap.rect.h == 20 && keycap.radius == 10, "keycap")
	testing.expect_value(t, keycap.rect.x + keycap.rect.w, open.x + open.w - 5)
	dividers := 0
	for c in gui.commands(&h.ui) do if c.kind == .Rect && c.rect.w == 1 && c.rect.h == 14 do dividers += 1
	testing.expect_value(t, dividers, 1)

	// The hints do nothing, and the card below them does not get the click.
	expect_no_action(t, click_text(t, &h, "Open"))

	testing.expect_value(t, click_text(t, &h, "HOME").breadcrumb_clicked, 0)
	testing.expect_value(t, click_text(t, &h, "Projects").breadcrumb_clicked, 1)

	r := click_text(t, &h, "Back to Home")
	testing.expect(t, r.esc_pressed && !r.activated, "esc bar")
	r = click_text(t, &h, "esc")
	testing.expect(t, r.esc_pressed && !r.activated, "its keycap is part of it")

	// The last card scrolls clear of the footer.
	gui.input_mouse_move(&h.ui, 100, 300)
	gui.input_scroll(&h.ui, 0, 1e6)
	settle(t, &h)
	last, ok := text_rect(&h.ui, "card-31")
	testing.expect(t, ok && last.y + last.h < esc.y, "last card clears the footer")

	r = key(&h, keymap.K_ESCAPE)
	testing.expect(t, r.esc_pressed && !r.activated, "Esc key")
	expect_no_action(t, key(&h, keymap.K_ESCAPE, repeat = true))

	// So does a selected row in the middle.
	h.selected = 16
	settle(t, &h)
	for i in ([?]int{19, 22, 25}) {
		h.selected = i
		settle(t, &h)
		row, shown := text_rect(&h.ui, TITLES[i])
		testing.expect(t, shown && row.y + row.h < esc.y, "selected card clears the footer")
	}

	// Without a key there is no keycap; without anything there are no bars.
	h.props.hints = hints[2:]
	settle(t, &h)
	keyless, _ := text_rect(&h.ui, "Keyless")
	bar := box_behind(t, &h.ui, "Keyless").rect
	testing.expect_value(t, bar.x + bar.w - keyless.x - keyless.w, 12)
	h.props.breadcrumbs, h.props.hints, h.props.esc = nil, nil, {}
	settle(t, &h)
	for c in gui.commands(&h.ui) do testing.expect(t, c.kind != .Shadow || c.rect.h != 30, "no bars")
}

@(test)
overview_arrow_keys_move_across_the_grid :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h, 8) // rows of 3, 3, 2
	defer harness_destroy(t, &h)
	settle(t, &h)

	Step :: struct {
		key:  keymap.Key,
		want: int,
	}
	steps := [?]Step {
		{keymap.K_LEFT, 0}, // start
		{keymap.K_UP, 0}, // top row
		{keymap.K_RIGHT, 1},
		{keymap.K_RIGHT, 2},
		{keymap.K_RIGHT, 3}, // on to the next row
		{keymap.K_LEFT, 2},
		{keymap.K_DOWN, 5},
		{keymap.K_DOWN, 7}, // short last row
		{keymap.K_DOWN, 7},
		{keymap.K_RIGHT, 7}, // end
		{keymap.K_UP, 4},
	}
	for s, i in steps {
		expect_no_action(t, key(&h, s.key))
		testing.expectf(t, h.selected == s.want, "step %d: selected %d, want %d", i, h.selected, s.want)
	}

	// Keys of one frame apply in order.
	gui.input_key(&h.ui, keymap.K_LEFT, true, {})
	gui.input_key(&h.ui, keymap.K_ENTER, true, {})
	r := frame(&h)
	testing.expect(t, r.activated && r.activated_index == 3 && r.activated_id == 103, "Enter opens the new selection")
	expect_no_action(t, key(&h, keymap.K_ENTER, repeat = true))

	// The selected card has the accent border and the deeper shadow, and so has
	// the one under the pointer; the others have a thin border.
	settle(t, &h)
	expect_lit :: proc(t: ^testing.T, h: ^Harness, lit: bit_set[0 ..< 8], loc := #caller_location) {
		theme := w.OVERVIEW_THEME_DEFAULT
		for i in 0 ..< 8 {
			card, _ := card_rect(&h.ui, i)
			border, ok := border_of(&h.ui, card)
			testing.expect(t, ok, "every card has a border", loc = loc)
			testing.expect_value(t, border.color, theme.card_selected_border if i in lit else theme.card_border, loc)
			testing.expect_value(t, border.border_width, 2 if i in lit else 1, loc)
			testing.expect_value(t, shadow_of(&h.ui, card), theme.card_selected_shadow if i in lit else theme.card_shadow, loc)
		}
	}
	expect_lit(t, &h, {3})
	second, _ := card_rect(&h.ui, 1)
	gui.input_mouse_move(&h.ui, center(second).x, center(second).y)
	settle(t, &h)
	expect_lit(t, &h, {1, 3})
	gui.input_mouse_move(&h.ui, -1, -1)

	// No selection: Enter does nothing, an arrow picks the first card.
	h.selected = -1
	expect_no_action(t, key(&h, keymap.K_ENTER))
	key(&h, keymap.K_DOWN)
	testing.expect_value(t, h.selected, 0)

	// Fewer cards than before pull the selection back in range.
	h.selected = 7
	h.props.cards = h.cards[:2]
	frame(&h)
	testing.expect_value(t, h.selected, 1)

	h.props.selected = nil
	expect_no_action(t, key(&h, keymap.K_DOWN))
	expect_no_action(t, key(&h, keymap.K_ENTER))
}

@(test)
overview_filter_takes_text_and_leaves_the_grid_its_keys :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h, 8, with_filter = true)
	defer harness_destroy(t, &h)
	h.props.filter_placeholder = "Filter"
	settle(t, &h)
	_, wanted := gui.text_input_wanted(&h.ui)
	testing.expect(t, wanted, "the filter has focus on open")
	_, ok := text_rect(&h.ui, "Filter")
	testing.expect(t, ok, "placeholder")

	// Empty filter: every arrow is the grid's.
	key(&h, keymap.K_RIGHT)
	key(&h, keymap.K_DOWN)
	testing.expect_value(t, h.selected, 4)

	gui.input_text(&h.ui, "ab")
	testing.expect(t, frame(&h).filter_changed, "filter_changed")
	testing.expect_value(t, string(h.filter[:]), "ab")
	testing.expect(t, !frame(&h).filter_changed, "filter_changed lasts one frame")

	// With text, Left and Right move the caret; Up and Down stay the grid's.
	key(&h, keymap.K_LEFT)
	testing.expect_value(t, h.selected, 4)
	key(&h, keymap.K_UP)
	testing.expect_value(t, h.selected, 1)

	// Enter typed right after text waits for the cards that text leads to.
	gui.input_text(&h.ui, "c")
	gui.input_key(&h.ui, keymap.K_ENTER, true, {})
	r := frame(&h)
	testing.expect(t, r.filter_changed && !r.activated, "Enter does not open a card of the old filter")
	h.props.cards = h.cards[5:6]
	testing.expect(t, gui.wants_frame(&h.ui, 0), "a frame follows")
	r = frame(&h)
	testing.expect(t, r.activated && r.activated_id == 105 && r.activated_index == 0, "Enter opens a card of the new filter")
	expect_no_action(t, frame(&h))

	// Enter during an IME composition belongs to the composition.
	gui.input_preedit(&h.ui, "に", 3)
	expect_no_action(t, key(&h, keymap.K_ENTER))
	gui.input_preedit(&h.ui, "", 0)
	testing.expect(t, key(&h, keymap.K_ESCAPE).esc_pressed, "Esc works from the filter")

	// A click on a card gives focus back to the filter; Tab goes to the grid,
	// where Left and Right are the grid's again.
	click_text(t, &h, "card-05")
	settle(t, &h)
	_, wanted = gui.text_input_wanted(&h.ui)
	testing.expect(t, wanted, "focus returns to the filter")
	h.props.cards = h.cards[:8]
	h.selected = 0
	key(&h, keymap.K_TAB)
	key(&h, keymap.K_RIGHT)
	testing.expect_value(t, h.selected, 1)
}

@(test)
overview_uses_the_host_theme :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h, 3)
	defer harness_destroy(t, &h)
	h.props.theme = w.OVERVIEW_THEME_DEFAULT
	h.props.theme.preview_bg = 0x112233FF
	h.props.theme.padding = 50
	settle(t, &h)
	n := 0
	for c in gui.commands(&h.ui) {
		if c.kind != .Rect || c.color != 0x112233FF do continue
		if n == 0 do testing.expect(t, c.rect.x == 50 && c.rect.y == 50, "host padding")
		n += 1
	}
	testing.expect_value(t, n, 3)

	// A theme that names no sizes still lays out a grid.
	h.props.theme = {preview_bg = 0x445566FF}
	settle(t, &h)
	n = 0
	for c in gui.commands(&h.ui) do if c.kind == .Rect && c.color == 0x445566FF && c.rect.w > 0 && c.rect.h > 0 do n += 1
	testing.expect_value(t, n, 3)
}

@(test)
overview_frames_do_not_allocate :: proc(t: ^testing.T) {
	h: Harness
	harness_init(t, &h, 32, with_filter = true)
	defer harness_destroy(t, &h)
	uv := [4]f32{0, 0, 1, 1}
	crumbs := [?]w.Overview_Crumb{{"HOME", 0xF5C2E7FF}, {label = "Projects"}}
	hints := [?]w.Overview_Hint{{"Open", "ret"}, {"More", "k"}}
	h.props.breadcrumbs = crumbs[:]
	h.props.hints = hints[:]
	h.props.esc = {"Close", "esc"}
	h.props.empty_title = "No matches"
	h.props.empty_primary = {"Search all", "ret"}
	for &c, i in h.cards {
		c.images = {{1, 1, uv}, {2, 1, uv}, {3, 1, uv}, {4, 1, uv}}
		c.image_aspects = 2
		c.image_count = i % 5
		c.preview_tint = 0x94E2D524 if i % 2 == 0 else 0
		c.title_in_badge = i % 3 == 0
		c.is_action_card = i == 31
		c.status_text = "busy"
		c.badge = "A"
		c.caption = "aside"
		c.sub_label = "2 items"
		c.closable = true
		c.has_menu = true
	}
	reserve(&h.filter, 64) // the host's buffer, not the widget's
	settle(t, &h)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	{
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = mem.tracking_allocator(&track)
		for _ in 0 ..< 5 do frame(&h) // idle
		testing.expect(t, !h.ui.has_damage, "an idle frame repaints nothing")
		for i in 0 ..< 20 {
			gui.input_mouse_move(&h.ui, f32(i * 40), 200)
			gui.input_scroll(&h.ui, 0, 30)
			key(&h, keymap.K_DOWN)
			if i % 5 == 0 {
				gui.input_text(&h.ui, "x")
				h.props.cards = h.cards[:0 if i % 10 == 0 else 32]
			}
			frame(&h)
		}
	}
	testing.expect_value(t, track.total_allocation_count, 0)
}
