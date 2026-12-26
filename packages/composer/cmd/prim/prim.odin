package prim

// Shared POD primitives for typed 2D GPU pipelines in packages/composer/cmd/*.
//
// Invariants:
// - Pure contextless POD types and math (imports nothing outside core/base).
// - All colours entering GPU pipelines are premultiplied RGBA (Porter-Duff "over").
// - Clip masks with w <= 0 or h <= 0 disable clipping (coverage = 1.0).

// Color_Premul is a premultiplied RGBA colour with components in [0, 1].
// Satisfies r <= a, g <= a, b <= a for standard Porter-Duff "over".
Color_Premul :: [4]f32

// Clip is an anti-aliased rounded rectangle clip mask in physical pixels.
// rect = {x, y, w, h}. When w <= 0 or h <= 0, clipping is disabled.
Clip :: struct {
	rect:   [4]f32,
	radius: f32,
}

CLIP_NONE :: Clip{}

// Push_Error reports why a primitive could not be appended to a pipeline buffer.
Push_Error :: enum u8 {
	None,
	Full,
	Invalid_Args,
	Backend_Unavailable,
}

// color_premul_from_straight converts straight [r, g, b, a] in [0, 1] to premultiplied RGBA.
color_premul_from_straight :: #force_inline proc "contextless" (c: [4]f32) -> Color_Premul {
	a := clamp(c[3], 0, 1)
	return {clamp(c[0], 0, 1) * a, clamp(c[1], 0, 1) * a, clamp(c[2], 0, 1) * a, a}
}

// color_premul_from_rgba8 converts 8-bit straight sRGB channels to premultiplied RGBA.
color_premul_from_rgba8 :: #force_inline proc "contextless" (r, g, b, a: u8) -> Color_Premul {
	af := f32(a) / 255.0
	return {(f32(r) / 255.0) * af, (f32(g) / 255.0) * af, (f32(b) / 255.0) * af, af}
}

// color_premul_from_u32 converts packed 0xRRGGBBAA (matching gui.Color) to premultiplied RGBA.
color_premul_from_u32 :: #force_inline proc "contextless" (rgba: u32) -> Color_Premul {
	r := u8((rgba >> 24) & 0xFF)
	g := u8((rgba >> 16) & 0xFF)
	b := u8((rgba >> 8) & 0xFF)
	a := u8(rgba & 0xFF)
	return color_premul_from_rgba8(r, g, b, a)
}

// color_premul_scale_alpha scales a premultiplied colour by an additional opacity factor in [0, 1].
color_premul_scale_alpha :: #force_inline proc "contextless" (c: Color_Premul, opacity: f32) -> Color_Premul {
	o := clamp(opacity, 0, 1)
	return {c[0] * o, c[1] * o, c[2] * o, c[3] * o}
}
