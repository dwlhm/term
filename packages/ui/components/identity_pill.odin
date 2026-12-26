package ui_components

// Identity pill (chrome-on-demand 9a, left): one floating pill holding the macOS traffic
// lights, the active tab's group badge and the active tab's title. The rest of the top bar
// stays empty. In fullscreen the traffic lights are gone and the pill starts at the badge (9p).

import ui ".."
import dl "../draw_list"

IDENTITY_PILL_H        :: f32(30.0)
IDENTITY_PILL_PAD_L    :: f32(10.0) // fullscreen: before the badge or title
IDENTITY_PILL_PAD_R    :: f32(12.0)
IDENTITY_PILL_GAP      :: f32(10.0)
IDENTITY_PILL_ALPHA    :: f32(0.94)
IDENTITY_TITLE_MAX     :: f32(320.0)
IDENTITY_TITLE_FONT_H  :: f32(15.6) // 12 px text; the UI font's line box is 1.3 × its size

// Between the traffic lights and the badge or title (windowed only).
IDENTITY_DIVIDER_W     :: f32(1.0)
IDENTITY_DIVIDER_H     :: f32(14.0)
IDENTITY_DIVIDER_COLOR :: [4]f32{1, 1, 1, 0.10}

// The pill's box-shadow on artboard 9a: drop shadow, dark outer rim, light inner rim, top highlight.
IDENTITY_SHADOW_Y      :: f32(4.0)
IDENTITY_SHADOW_BLUR   :: f32(14.0)
IDENTITY_SHADOW_COLOR  :: [4]f32{0, 0, 0, 0.4}
IDENTITY_RIM_W         :: f32(1.0)
IDENTITY_RIM_OUTER     :: [4]f32{0, 0, 0, 0.35}
IDENTITY_RIM_INNER     :: [4]f32{1, 1, 1, 0.06}
IDENTITY_HIGHLIGHT     :: [4]f32{1, 1, 1, 0.09}

IDENTITY_BADGE_H       :: f32(16.0)
IDENTITY_BADGE_PAD_X   :: f32(5.0)
IDENTITY_BADGE_RADIUS  :: f32(4.0)
IDENTITY_BADGE_FONT_H  :: f32(11.7) // 9 px text
IDENTITY_BADGE_NAME_MAX :: f32(120.0)
IDENTITY_BADGE_NAME_BUF :: 128
IDENTITY_BADGE_HOVER_TINT :: [4]f32{1, 1, 1, 0.18}

// Identity_Pill_Part names the pill part under the mouse.
Identity_Pill_Part :: enum u8 {
	None,
	Group,
	Title,
}

Identity_Pill_Props :: struct {
	screen_w:          f32,
	bar_h:             f32,
	offset_y:          f32, // fullscreen slide-in offset (≤ 0)
	alpha:             f32,
	scale:             f32,
	interactive:       bool,
	is_fullscreen:     bool,
	traffic_clearance: f32, // x where the native traffic lights end (windowed only)
	window_margin:     f32,
	title:             string,
	group_name:        string, // "" = the tab has no group
	group_color:       [4]f32,
	hovered:           Identity_Pill_Part,
	measure:           Text_Measure,
}

Resolved_Identity_Pill :: struct {
	bar_box:       ui.Ui_Box,
	pill_box:      ui.Ui_Box,
	divider_box:   ui.Ui_Box, // empty in fullscreen
	badge_box:    ui.Ui_Box,
	badge_text:    ui.Ui_Box,
	title_box:     ui.Ui_Box,
	badge_buf:     [IDENTITY_BADGE_NAME_BUF]u8,
	badge_len:     int,
	has_badge:     bool,
	visible:       bool,
}

@(private = "file")
_uppercase_into :: proc "contextless" (dst: []u8, src: string) -> string {
	n := min(len(src), len(dst))
	if n < len(src) {
		for n > 0 && (src[n] & 0xC0) == 0x80 {
			n -= 1
		}
	}
	for i in 0..<n {
		c := src[i]
		dst[i] = c - ('a' - 'A') if (c >= 'a' && c <= 'z') else c
	}
	return string(dst[:n])
}

// _visible_part cuts off what lies above the window's top edge (y < 0).
@(private = "file")
_visible_part :: proc "contextless" (b: ui.Ui_Box) -> ui.Ui_Box {
	r := b.rect
	top := max(r[1], 0)
	return ui.box_from_rect({r[0], top, r[2], r[1] + r[3] - top})
}

// identity_badge_text returns the uppercased group name stored on a resolved pill.
identity_badge_text :: proc "contextless" (res: ^Resolved_Identity_Pill) -> string {
	if res == nil do return ""
	return string(res.badge_buf[:res.badge_len])
}

identity_pill_resolve :: proc(scene: ^ui.Ui_Scene, props: Identity_Pill_Props) -> Resolved_Identity_Pill {
	res: Resolved_Identity_Pill
	if props.alpha <= 0.001 || props.bar_h <= 0 || props.screen_w <= 0 do return res

	s := max(f32(1.0), props.scale)
	margin := max(8.0 * s, props.window_margin)
	pill_h := min(IDENTITY_PILL_H * s, props.bar_h)
	pill_y := (props.bar_h - pill_h) * 0.5 + props.offset_y
	res.bar_box = ui.box_from_rect({0, props.offset_y, props.screen_w, props.bar_h})

	// The pill grows from its left edge; its contents decide the width.
	gap := IDENTITY_PILL_GAP * s
	divider_w := IDENTITY_DIVIDER_W * s
	lead_w := IDENTITY_PILL_PAD_L * s
	if !props.is_fullscreen {
		lead_w = max(f32(0), props.traffic_clearance - margin) + 2 * gap + divider_w
	}
	title := props.title if len(props.title) > 0 else "Shell"
	title_w := min(measure_text(props.measure, title, IDENTITY_TITLE_FONT_H * s), IDENTITY_TITLE_MAX * s)

	res.has_badge = len(props.group_name) > 0
	badge_w: f32 = 0
	badge_name_w: f32 = 0
	if res.has_badge {
		upper := _uppercase_into(res.badge_buf[:], props.group_name)
		res.badge_len = len(upper)
		badge_name_w = min(measure_text(props.measure, upper, IDENTITY_BADGE_FONT_H * s), IDENTITY_BADGE_NAME_MAX * s)
		badge_w = 2 * IDENTITY_BADGE_PAD_X * s + badge_name_w
	}
	content_w := title_w + ((badge_w + gap) if res.has_badge else 0)
	max_w := max(f32(0), props.screen_w - 2 * margin)
	pill_w := min(lead_w + content_w + IDENTITY_PILL_PAD_R * s, max_w)
	res.pill_box = ui.box_from_rect({margin, pill_y, pill_w, pill_h})

	inner := res.pill_box
	lead := ui.box_cut_left(&inner, lead_w)
	if !props.is_fullscreen {
		_ = ui.box_cut_right(&lead, gap)
		res.divider_box = ui.box_center_y(ui.box_cut_right(&lead, divider_w), IDENTITY_DIVIDER_H * s)
	}
	_ = ui.box_cut_right(&inner, IDENTITY_PILL_PAD_R * s)
	if res.has_badge {
		slot := ui.box_cut_left(&inner, badge_w, gap)
		res.badge_box = ui.box_center_y(slot, IDENTITY_BADGE_H * s)
		text_row := ui.box_inset(res.badge_box, IDENTITY_BADGE_PAD_X * s, 0)
		res.badge_text = ui.box_center_y(ui.box_cut_left(&text_row, badge_name_w), IDENTITY_BADGE_FONT_H * s)
	}
	res.title_box = ui.box_center_y(inner, IDENTITY_TITLE_FONT_H * s)
	res.visible = true

	if scene == nil do return res
	if props.interactive {
		// While the fullscreen bar slides in, the part above the window takes no clicks.
		bg := _visible_part(res.bar_box)
		ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{kind = .Top_Bar_Background, box = bg, cursor = .Default})
		if pill := _visible_part(res.pill_box); pill.rect[3] > 0 {
			ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{kind = .Identity_Title, box = pill, cursor = .Pointer})
		}
		if badge := _visible_part(res.badge_box); res.has_badge && badge.rect[3] > 0 {
			ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{kind = .Identity_Group, box = badge, cursor = .Pointer})
		}
	}
	ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{kind = .Identity_Title, box = res.pill_box})
	if !props.is_fullscreen {
		ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{box = res.divider_box, parent_box = res.pill_box, has_parent = true})
	}
	if res.has_badge {
		ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{kind = .Identity_Group, box = res.badge_box, parent_box = res.pill_box, has_parent = true})
		ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{box = res.badge_text, parent_box = res.badge_box, has_parent = true})
	}
	ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{box = res.title_box, parent_box = res.pill_box, has_parent = true})
	return res
}

identity_pill_emit :: proc(draw_list: ^dl.Ui_Draw_List, res: ^Resolved_Identity_Pill, props: Identity_Pill_Props) {
	if draw_list == nil || res == nil || !res.visible do return
	s := max(f32(1.0), props.scale)
	a := clamp(props.alpha, f32(0), f32(1))
	pr := ui.box_rect(res.pill_box)
	if pr[2] <= 0 || pr[3] <= 0 do return
	radius := pr[3] * 0.5

	rim := IDENTITY_RIM_W * s
	dl.ui_draw_box_shadow(draw_list, pr, ui.color_with_alpha(IDENTITY_SHADOW_COLOR, a), radius, IDENTITY_SHADOW_Y * s, IDENTITY_SHADOW_BLUR * s)
	dl.ui_draw_box_shadow(draw_list, pr, ui.color_with_alpha(IDENTITY_RIM_OUTER, a), radius, spread = rim)
	dl.ui_draw_rounded_rect(draw_list, pr, ui.color_with_alpha(ui.COLOR_CHROME_RAISED, IDENTITY_PILL_ALPHA * a), radius)
	dl.ui_draw_border(draw_list, pr, ui.color_with_alpha(IDENTITY_RIM_INNER, a), radius, border_width = rim)
	// The highlight covers the straight part of the top edge; the corners keep only the inner rim.
	if top_w := pr[2] - 2 * radius; top_w > 0 {
		dl.ui_draw_rect(draw_list, {pr[0] + radius, pr[1], top_w, rim}, ui.color_with_alpha(IDENTITY_HIGHLIGHT, a))
	}
	if dr := ui.box_rect(res.divider_box); dr[2] > 0 && dr[3] > 0 {
		dl.ui_draw_rect(draw_list, dr, ui.color_with_alpha(IDENTITY_DIVIDER_COLOR, a))
	}

	if res.has_badge {
		br := ui.box_rect(res.badge_box)
		if props.hovered == .Group {
			halo := [4]f32{br[0] - 3 * s, br[1] - 2 * s, br[2] + 6 * s, br[3] + 4 * s}
			dl.ui_draw_rounded_rect(draw_list, halo, ui.color_with_alpha(ui.COLOR_CHROME_HOVER, a), (IDENTITY_BADGE_RADIUS + 2) * s)
		}
		badge_fill := [4]f32{props.group_color[0], props.group_color[1], props.group_color[2], 1.0}
		dl.ui_draw_rounded_rect(draw_list, br, ui.color_with_alpha(badge_fill, a), IDENTITY_BADGE_RADIUS * s)
		if props.hovered == .Group {
			dl.ui_draw_rounded_rect(draw_list, br, ui.color_with_alpha(IDENTITY_BADGE_HOVER_TINT, a), IDENTITY_BADGE_RADIUS * s)
		}
		nr := ui.box_rect(res.badge_text)
		dl.ui_draw_text_bold(draw_list, nr, identity_badge_text(res), ui.color_with_alpha(ui.COLOR_WINDOW_BG, a), {nr[0], nr[1], nr[0] + nr[2], nr[1] + nr[3]})
	}

	tr := ui.box_rect(res.title_box)
	if props.hovered == .Title && tr[2] > 0 && pr[3] > 6 * s {
		pad_x := 6 * s
		pad_y := 3 * s
		hx := max(pr[0] + 3 * s, tr[0] - pad_x)
		hr := min(pr[0] + pr[2] - 3 * s, tr[0] + tr[2] + pad_x)
		if hr > hx {
			hh := pr[3] - 2 * pad_y
			dl.ui_draw_rounded_rect(draw_list, {hx, pr[1] + pad_y, hr - hx, hh}, ui.color_with_alpha(ui.COLOR_CHROME_HOVER, a), hh * 0.5)
		}
	}
	title := props.title if len(props.title) > 0 else "Shell"
	dl.ui_draw_text_bold(draw_list, tr, title, ui.color_with_alpha(ui.COLOR_CHROME_TEXT, a), {tr[0], tr[1], tr[0] + tr[2], tr[1] + tr[3]})
}
