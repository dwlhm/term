package term

// The identity pill's draw commands against artboard 9a (FocusIdle).

import "core:math"
import "core:strings"
import "core:testing"
import gui "../../../packages/gui"

@(private = "file")
GROUP_COLOR :: gui.Color(0x94E2D5FF)
@(private = "file")
DIVIDER_COLOR :: gui.Color(0xFFFFFF1A)
@(private = "file")
HOVER_BG :: gui.Color(0x34333180)

@(private = "file")
_ui_init :: proc(t: ^testing.T, u: ^gui.Ui) {
	cfg := gui.DEFAULT_CONFIG
	cfg.measure_text = proc(_: rawptr, s: string, sz: f32) -> [2]f32 { return {f32(len(s)) * 7, sz * 1.2} }
	testing.expect_value(t, gui.init(u, cfg), nil)
}

@(private = "file")
_props :: proc() -> Gui_Pill_Props {
	return {
		screen_w          = 1280,
		bar_h             = 52,
		alpha             = 1,
		interactive       = true,
		traffic_clearance = 79,
		window_margin     = 8,
		title             = "api",
		group_name        = "api",
		group_color       = GROUP_COLOR,
	}
}

@(private = "file")
_build :: proc(u: ^gui.Ui, props: Gui_Pill_Props) -> Gui_Pill_Geometry {
	gui.frame_begin(u, 1280, 800, 0)
	res := gui_pill_build(u, props)
	gui.frame_end(u)
	return res
}

@(private = "file")
_text_cmd :: proc(t: ^testing.T, u: ^gui.Ui, text: string, loc := #caller_location) -> (found: gui.Cmd) {
	for c in gui.commands(u) {
		if c.kind == .Text && c.text == text do return c
	}
	testing.expectf(t, false, "no text command %q", text, loc = loc)
	return
}

@(private = "file")
_rect_cmd :: proc(t: ^testing.T, u: ^gui.Ui, color: gui.Color, loc := #caller_location) -> (found: gui.Cmd) {
	for c in gui.commands(u) {
		if c.kind == .Rect && c.color == color do return c
	}
	testing.expectf(t, false, "no rect of colour %08x", u32(color), loc = loc)
	return
}

@(test)
test_identity_pill_matches_artboard_9a :: proc(t: ^testing.T) {
	u: gui.Ui
	_ui_init(t, &u)
	defer gui.destroy(&u)
	geom := _build(&u, _props())

	pill := _rect_cmd(t, &u, 0x1C1B1AF0)
	testing.expect_value(t, pill.rect.h, f32(34))
	testing.expect_value(t, pill.radius, f32(17))
	testing.expect_value(t, pill.top_highlight, gui.Color(0xFFFFFF17))
	testing.expect_value(t, pill.bottom_shade, gui.Color(0x00000059))

	divider := _rect_cmd(t, &u, DIVIDER_COLOR)
	testing.expect_value(t, [2]f32{divider.rect.w, divider.rect.h}, [2]f32{1, 14})
	testing.expect_value(t, divider.rect.x, f32(79 + 10))

	badge := _rect_cmd(t, &u, GROUP_COLOR)
	testing.expect_value(t, badge.rect.h, f32(16))
	testing.expect_value(t, badge.radius, f32(4))
	testing.expect_value(t, badge.rect.x, divider.rect.x + 1 + 10)

	name := _text_cmd(t, &u, "API")
	testing.expect_value(t, name.font_size, f32(9))
	testing.expect_value(t, name.font_weight, gui.Font_Weight.Bold)
	testing.expect_value(t, name.color, gui.Color(0x100F0FFF))
	testing.expect_value(t, name.rect.x, badge.rect.x + 5)

	title := _text_cmd(t, &u, "api")
	testing.expect_value(t, title.font_size, f32(12))
	testing.expect_value(t, title.font_weight, gui.Font_Weight.Semi_Bold)
	testing.expect_value(t, title.color, gui.Color(0xCECDC3FF))
	testing.expect_value(t, title.rect.x, badge.rect.x + badge.rect.w + 10)

	mid := geom.pill_rect.y + geom.pill_rect.h * 0.5
	for c in ([?]gui.Cmd{divider, badge, name, title}) {
		testing.expectf(t, math.abs(c.rect.y + c.rect.h * 0.5 - mid) <= 0.5, "%v is off the pill's middle: %v", c.kind, c.rect)
	}
}

@(test)
test_identity_pill_fullscreen_starts_at_the_group :: proc(t: ^testing.T) {
	u: gui.Ui
	_ui_init(t, &u)
	defer gui.destroy(&u)
	props := _props()
	props.is_fullscreen = true
	geom := _build(&u, props)
	testing.expect_value(t, _rect_cmd(t, &u, GROUP_COLOR).rect.x, geom.pill_rect.x + 7)
	for c in gui.commands(&u) do testing.expect(t, c.color != DIVIDER_COLOR, "no divider")

	props.group_name = ""
	geom = _build(&u, props)
	testing.expect_value(t, _text_cmd(t, &u, "api").rect.x, geom.pill_rect.x + 10)
}

@(test)
test_identity_pill_fades_as_one :: proc(t: ^testing.T) {
	u: gui.Ui
	_ui_init(t, &u)
	defer gui.destroy(&u)
	props := _props()
	props.alpha = 0.5
	_build(&u, props)
	drawn := 0
	for c in gui.commands(&u) {
		if c.kind == .Clip_Push || c.kind == .Clip_Pop do continue
		drawn += 1
		testing.expectf(t, c.opacity == 0.5, "%v has opacity %v, want the pill's 0.5", c.kind, c.opacity)
	}
	testing.expect(t, drawn > 0, "a half shown pill draws")
}

@(test)
test_identity_pill_long_names_keep_their_start :: proc(t: ^testing.T) {
	u: gui.Ui
	_ui_init(t, &u)
	defer gui.destroy(&u)
	long := strings.repeat("a", 100, context.temp_allocator)
	props := _props()
	props.title, props.group_name = long, long
	geom := _build(&u, props)

	title := _text_cmd(t, &u, long)
	testing.expect_value(t, title.rect.x, geom.title_text_rect.x)
	name := _text_cmd(t, &u, strings.to_upper(long, context.temp_allocator))
	testing.expect_value(t, name.rect.x, geom.badge_rect.x + BADGE_PAD_X)
}

@(test)
test_identity_pill_hover_and_hit_parts :: proc(t: ^testing.T) {
	u: gui.Ui
	_ui_init(t, &u)
	defer gui.destroy(&u)
	props := _props()
	geom := _build(&u, props)
	b, l := geom.badge_rect, geom.title_text_rect
	testing.expect_value(t, gui_pill_part_at(&geom, b.x + b.w * 0.5, b.y + b.h * 0.5), Gui_Pill_Part.Group)
	testing.expect_value(t, gui_pill_part_at(&geom, l.x + l.w * 0.5, l.y + l.h * 0.5), Gui_Pill_Part.Title)
	testing.expect_value(t, gui_pill_part_at(&geom, geom.pill_rect.x + 1, b.y), Gui_Pill_Part.None)

	props.hovered = .Title
	_build(&u, props)
	_rect_cmd(t, &u, HOVER_BG)
	_rect_cmd(t, &u, GROUP_COLOR)

	props.hovered = .Group
	_build(&u, props)
	for c in gui.commands(&u) {
		testing.expect(t, c.kind != .Rect || (c.color != GROUP_COLOR && c.color != HOVER_BG), "only the badge is lit")
	}

	props.group_name = ""
	geom = _build(&u, props)
	testing.expect(t, !geom.has_badge, "no group: no badge")
}
