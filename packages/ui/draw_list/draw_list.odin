package draw_list

import "base:runtime"

// Ui_Cmd_Kind discriminates declarative drawing primitives.
Ui_Cmd_Kind :: enum {
	Rect,
	Rounded_Rect,
	Border,
	Text_Run,
	Icon,
	Shadow,
	Image,
}

// Ui_Image names a picture the renderer looks up by key; key 0 is no picture. A picture
// whose pixels change under the same key needs a new version, so that it is drawn again.
Ui_Image :: struct {
	key:     u64,
	version: u64,
}

// Ui_Draw_Cmd is a pure geometric command with no GPU dependencies.
// rect: [x, y, width, height] in logical/physical pixels
// color: [r, g, b, a] in normalized sRGB (0.0 .. 1.0)
// border_color: [r, g, b, a] in normalized sRGB (0.0 .. 1.0)
// radius: corner radius for rounded rect / border / shadow / image
// border_width: stroke width for outline border (default 1.0)
// text: text payload for Text_Run
// clip_rect: [min_x, min_y, max_x, max_y] bounding scissor (all zeroes = no clip)
// image: picture payload for Image; color multiplies it
// uv: [min_u, min_v, max_u, max_v] part of the picture that fills rect (0.0 .. 1.0)
Ui_Draw_Cmd :: struct {
	kind:         Ui_Cmd_Kind,
	rect:         [4]f32,
	color:        [4]f32,
	border_color: [4]f32,
	radius:       f32,
	border_width: f32,
	text:         string,
	clip_rect:    [4]f32,
	image:        Ui_Image,
	uv:           [4]f32,
}

// Ui_Draw_List holds an ordered sequence of 2D drawing primitives.
Ui_Draw_List :: struct {
	commands:  [dynamic]Ui_Draw_Cmd,
	allocator: runtime.Allocator,
}

// ui_draw_list_init initializes the draw list buffer.
ui_draw_list_init :: proc(dl: ^Ui_Draw_List, allocator := context.allocator) {
	if dl == nil do return
	dl.allocator = allocator
	dl.commands = make([dynamic]Ui_Draw_Cmd, allocator)
}

// ui_draw_list_destroy deallocates the commands slice.
ui_draw_list_destroy :: proc(dl: ^Ui_Draw_List) {
	if dl == nil do return
	delete(dl.commands)
	dl.commands = nil
}

// ui_draw_list_clear resets command count without releasing capacity.
ui_draw_list_clear :: proc(dl: ^Ui_Draw_List) {
	if dl == nil do return
	clear(&dl.commands)
}

// ui_draw_rect appends a flat filled rectangle command.
ui_draw_rect :: proc(dl: ^Ui_Draw_List, rect: [4]f32, color: [4]f32, clip_rect: [4]f32 = {}) {
	if dl == nil do return
	cmd := Ui_Draw_Cmd{
		kind      = .Rect,
		rect      = rect,
		color     = color,
		clip_rect = clip_rect,
	}
	append(&dl.commands, cmd)
}

// ui_draw_rounded_rect appends a filled rounded rectangle command.
ui_draw_rounded_rect :: proc(dl: ^Ui_Draw_List, rect: [4]f32, color: [4]f32, radius: f32, clip_rect: [4]f32 = {}) {
	if dl == nil do return
	cmd := Ui_Draw_Cmd{
		kind      = .Rounded_Rect,
		rect      = rect,
		color     = color,
		radius    = radius,
		clip_rect = clip_rect,
	}
	append(&dl.commands, cmd)
}

// ui_draw_image appends the uv part of a picture, stretched over rect. A picture the
// renderer does not have draws nothing.
ui_draw_image :: proc(
	dl: ^Ui_Draw_List,
	rect: [4]f32,
	image: Ui_Image,
	radius: f32 = 0,
	uv: [4]f32 = {0, 0, 1, 1},
	color: [4]f32 = {1, 1, 1, 1},
	clip_rect: [4]f32 = {},
) {
	if dl == nil || image.key == 0 do return
	cmd := Ui_Draw_Cmd{
		kind      = .Image,
		rect      = rect,
		color     = color,
		radius    = radius,
		clip_rect = clip_rect,
		image     = image,
		uv        = uv,
	}
	append(&dl.commands, cmd)
}

// ui_draw_border appends an outline border command with optional corner radius.
ui_draw_border :: proc(
	dl: ^Ui_Draw_List,
	rect: [4]f32,
	border_color: [4]f32,
	radius: f32 = 0,
	clip_rect: [4]f32 = {},
	border_width: f32 = 1.0,
) {
	if dl == nil do return
	cmd := Ui_Draw_Cmd{
		kind         = .Border,
		rect         = rect,
		border_color = border_color,
		radius       = radius,
		border_width = border_width,
		clip_rect    = clip_rect,
	}
	append(&dl.commands, cmd)
}

// ui_draw_ellipse_ring appends a 3D perspective elliptical ring command.
ui_draw_ellipse_ring :: proc(
	dl: ^Ui_Draw_List,
	center: [2]f32,
	radius_x, radius_y: f32,
	border_color: [4]f32,
	border_width: f32 = 1.5,
	inner_color: [4]f32 = {},
	clip_rect: [4]f32 = {},
) {
	if dl == nil || radius_x <= 0 || radius_y <= 0 do return
	cmd := Ui_Draw_Cmd{
		kind         = .Border,
		rect         = {center.x - radius_x, center.y - radius_y, radius_x * 2.0, radius_y * 2.0},
		color        = inner_color,
		border_color = border_color,
		radius       = -1.0,
		border_width = border_width,
		clip_rect    = clip_rect,
	}
	append(&dl.commands, cmd)
}

// ui_draw_water_surface emits the full-window water heightfield master quad.
ui_draw_water_surface :: proc(
	dl: ^Ui_Draw_List,
	rect: [4]f32,
	wave_count: int,
	base_color: [4]f32,
	clip_rect: [4]f32 = {},
) {
	if dl == nil || wave_count <= 0 do return
	cmd := Ui_Draw_Cmd{
		kind         = .Border,
		rect         = rect,
		color        = base_color,
		border_color = {},
		radius       = f32(wave_count),
		border_width = -999.0,
		clip_rect    = clip_rect,
	}
	append(&dl.commands, cmd)
}

// ui_draw_water_wave_record appends a wave record for multi-wave heightfield interference.
ui_draw_water_wave_record :: proc(
	dl: ^Ui_Draw_List,
	x, y, time, max_t, strength: f32,
) {
	if dl == nil do return
	cmd := Ui_Draw_Cmd{
		kind         = .Border,
		rect         = {x, y, 0, 0},
		color        = {},
		border_color = {max_t, strength, 0, 0},
		radius       = time,
		border_width = -997.0,
		clip_rect    = {},
	}
	append(&dl.commands, cmd)
}

// ui_draw_text appends a text run command.
ui_draw_text :: proc(dl: ^Ui_Draw_List, rect: [4]f32, text: string, color: [4]f32, clip_rect: [4]f32 = {}) {
	if dl == nil do return
	cmd := Ui_Draw_Cmd{
		kind      = .Text_Run,
		rect      = rect,
		color     = color,
		text      = text,
		clip_rect = clip_rect,
	}
	append(&dl.commands, cmd)
}

// ui_draw_text_bold appends a bold text run command (synthetic weight boost in fragment shader).
ui_draw_text_bold :: proc(dl: ^Ui_Draw_List, rect: [4]f32, text: string, color: [4]f32, clip_rect: [4]f32 = {}) {
	if dl == nil do return
	cmd := Ui_Draw_Cmd{
		kind         = .Text_Run,
		rect         = rect,
		color        = color,
		border_width = 1.0,
		text         = text,
		clip_rect    = clip_rect,
	}
	append(&dl.commands, cmd)
}

// ui_draw_shadow appends a drop-shadow command with configurable blur radius.
ui_draw_shadow :: proc(
	dl: ^Ui_Draw_List,
	rect: [4]f32,
	color: [4]f32,
	radius: f32,
	clip_rect: [4]f32 = {},
	blur_radius: f32 = 14.0,
) {
	if dl == nil do return
	cmd := Ui_Draw_Cmd{
		kind         = .Shadow,
		rect         = rect,
		color        = color,
		border_color = {blur_radius, 0, 0, 0},
		radius       = radius,
		clip_rect    = clip_rect,
	}
	append(&dl.commands, cmd)
}

// CSS blurs a shadow edge with a Gaussian of standard deviation blur/2, centred on the edge
// (https://www.w3.org/TR/css-backgrounds-3/#shadow-blur, 5% tolerance per pixel). The shadow
// shader fades with a smoothstep from 0.45 B inside its edge to B outside it. These two
// factors, from the slope and the midpoint of both curves, turn a CSS blur into B and an inset.
BOX_SHADOW_BLUR_SCALE :: f32(1.297)
BOX_SHADOW_INSET      :: f32(0.357)

// ui_draw_box_shadow draws an outer CSS box-shadow of `rect`: `0 offset_y blur spread color`.
ui_draw_box_shadow :: proc(
	dl: ^Ui_Draw_List,
	rect: [4]f32,
	color: [4]f32,
	radius: f32,
	offset_y: f32 = 0,
	blur: f32 = 0,
	spread: f32 = 0,
) {
	if dl == nil do return
	grow := spread - max(blur, 0) * BOX_SHADOW_INSET
	grow = max(grow, -0.5 * min(rect[2], rect[3]))
	r := [4]f32{rect[0] - grow, rect[1] - grow + offset_y, rect[2] + 2 * grow, rect[3] + 2 * grow}
	corner := max(radius + grow, 0)
	if blur <= 0 {
		ui_draw_rounded_rect(dl, r, color, corner)
		return
	}
	ui_draw_shadow(dl, r, color, corner, {}, blur * BOX_SHADOW_BLUR_SCALE)
}

@(private = "file")
_fnv1a_bytes :: #force_inline proc "contextless" (h: u64, data: []byte) -> u64 {
	hash := h
	for b in data {
		hash = (hash ~ u64(b)) * 1099511628211
	}
	return hash
}

// ui_draw_list_hash computes an FNV-1a 64-bit hash over screen dimensions and all draw commands.
ui_draw_list_hash :: proc "contextless" (dl: ^Ui_Draw_List, screen_w, screen_h: f32) -> u64 {
	hash: u64 = 14695981039346656037
	dims := [2]f32{screen_w, screen_h}
	hash = _fnv1a_bytes(hash, ([^]byte)(&dims)[:size_of(dims)])
	if dl == nil do return hash

	for i in 0..<len(dl.commands) {
		cmd := dl.commands[i]
		kind_u := u32(cmd.kind)
		hash = _fnv1a_bytes(hash, ([^]byte)(&kind_u)[:size_of(u32)])
		hash = _fnv1a_bytes(hash, ([^]byte)(&cmd.rect)[:size_of([4]f32)])
		hash = _fnv1a_bytes(hash, ([^]byte)(&cmd.color)[:size_of([4]f32)])
		hash = _fnv1a_bytes(hash, ([^]byte)(&cmd.border_color)[:size_of([4]f32)])
		hash = _fnv1a_bytes(hash, ([^]byte)(&cmd.radius)[:size_of(f32)])
		hash = _fnv1a_bytes(hash, ([^]byte)(&cmd.border_width)[:size_of(f32)])
		hash = _fnv1a_bytes(hash, ([^]byte)(&cmd.clip_rect)[:size_of([4]f32)])
		hash = _fnv1a_bytes(hash, ([^]byte)(&cmd.image)[:size_of(Ui_Image)])
		hash = _fnv1a_bytes(hash, ([^]byte)(&cmd.uv)[:size_of([4]f32)])
		if len(cmd.text) > 0 {
			hash = _fnv1a_bytes(hash, transmute([]byte)(cmd.text))
		}
	}
	return hash
}
