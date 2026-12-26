package text_field_demo

// Translates gui's Cmd list into SDL_Renderer calls (Rect, Border, Text,
// Clip_Push, Clip_Pop), plus the F1 debug overlay drawing grapheme boundary
// ticks from text_carets.

import "core:c"
import "core:math"
import "vendor:sdl3"
import gui "../.."

@(private = "file")
unpack_rgba :: proc "contextless" (col: gui.Color) -> (r, g, b, a: u8) {
	v := u32(col)
	return u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v)
}

@(private = "file")
rect_from_layout :: proc "contextless" (r: gui.Layout_Rect) -> sdl3.Rect {
	x0 := c.int(math.floor(r.x))
	y0 := c.int(math.floor(r.y))
	x1 := c.int(math.ceil(r.x + r.w))
	y1 := c.int(math.ceil(r.y + r.h))
	return {x = x0, y = y0, w = max(x1 - x0, 0), h = max(y1 - y0, 0)}
}

@(private = "file")
rect_intersect :: proc "contextless" (a, b: sdl3.Rect) -> sdl3.Rect {
	x0 := max(a.x, b.x)
	y0 := max(a.y, b.y)
	x1 := min(a.x + a.w, b.x + b.w)
	y1 := min(a.y + a.h, b.y + b.h)
	return {x = x0, y = y0, w = max(x1 - x0, 0), h = max(y1 - y0, 0)}
}

@(private = "file")
draw_border :: proc(ren: ^sdl3.Renderer, r: gui.Layout_Rect, bw: f32) {
	t := min(bw, min(r.w, r.h) * 0.5)
	if t <= 0 do return
	top := sdl3.FRect{x = r.x, y = r.y, w = r.w, h = t}
	bot := sdl3.FRect{x = r.x, y = r.y + r.h - t, w = r.w, h = t}
	left := sdl3.FRect{x = r.x, y = r.y + t, w = t, h = max(r.h - 2 * t, 0)}
	right := sdl3.FRect{x = r.x + r.w - t, y = r.y + t, w = t, h = max(r.h - 2 * t, 0)}
	_ = sdl3.RenderFillRect(ren, &top)
	_ = sdl3.RenderFillRect(ren, &bot)
	if left.h > 0 {
		_ = sdl3.RenderFillRect(ren, &left)
		_ = sdl3.RenderFillRect(ren, &right)
	}
}

@(private = "file")
draw_debug_grapheme_ticks :: proc(ren: ^sdl3.Renderer, fa: ^Font_Atlas, cmd: gui.Cmd) {
	xs: [1024]f32
	n, ok := font_text_carets(fa, cmd.text, cmd.font_size, xs[:])
	if !ok || n == 0 do return

	_ = sdl3.SetRenderDrawColor(ren, 245, 194, 231, 220) // Catppuccin pink
	y0 := cmd.rect.y
	y1 := cmd.rect.y + cmd.rect.h
	tick_h: f32 = 4
	for i in 0 ..< n {
		tx := cmd.rect.x + xs[i]
		// Top tick and bottom tick so glyphs remain legible while caret
		// alignment is easy to judge by eye.
		_ = sdl3.RenderLine(ren, tx, y0, tx, y0 + tick_h)
		_ = sdl3.RenderLine(ren, tx, y1 - tick_h, tx, y1)
	}
}

render_gui_commands :: proc(ren: ^sdl3.Renderer, fa: ^Font_Atlas, cmds: []gui.Cmd, show_debug_ticks: bool) {
	_ = sdl3.SetRenderDrawBlendMode(ren, sdl3.BLENDMODE_BLEND)

	clips: [64]sdl3.Rect
	clip_depth := 0

	for cmd in cmds {
		switch cmd.kind {
		case .Rect:
			r, g, b, a := unpack_rgba(cmd.color)
			_ = sdl3.SetRenderDrawColor(ren, r, g, b, a)
			fr := sdl3.FRect{x = cmd.rect.x, y = cmd.rect.y, w = cmd.rect.w, h = cmd.rect.h}
			_ = sdl3.RenderFillRect(ren, &fr)

		case .Border:
			r, g, b, a := unpack_rgba(cmd.color)
			_ = sdl3.SetRenderDrawColor(ren, r, g, b, a)
			draw_border(ren, cmd.rect, cmd.border_width)

		case .Text:
			r, g, b, a := unpack_rgba(cmd.color)
			font_draw_text(fa, cmd.text, cmd.rect.x, cmd.rect.y, cmd.rect.h, cmd.font_size, r, g, b, a)
			if show_debug_ticks && clip_depth > 0 {
				draw_debug_grapheme_ticks(ren, fa, cmd)
			}

		case .Clip_Push:
			cr := rect_from_layout(cmd.rect)
			if clip_depth > 0 {
				cr = rect_intersect(clips[clip_depth - 1], cr)
			}
			if clip_depth < len(clips) {
				clips[clip_depth] = cr
				clip_depth += 1
				_ = sdl3.SetRenderClipRect(ren, &clips[clip_depth - 1])
			}

		case .Clip_Pop:
			if clip_depth > 0 {
				clip_depth -= 1
				if clip_depth > 0 {
					_ = sdl3.SetRenderClipRect(ren, &clips[clip_depth - 1])
				} else {
					_ = sdl3.SetRenderClipRect(ren, nil)
				}
			}

		case .Shadow, .Image, .Custom:
			// The demo builds no node with these.
		}
	}

	if clip_depth > 0 {
		_ = sdl3.SetRenderClipRect(ren, nil)
	}
}
