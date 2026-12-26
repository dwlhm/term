package instance

// Terminal_Uniforms: Canonical 64-byte aligned uniform record matching MSL/WGSL.
Terminal_Uniforms :: struct {
	screen_w:     f32,
	screen_h:     f32,
	cell_w:       f32,
	cell_h:       f32,
	cols:         u32,
	rows:         u32,
	pad_x:        f32,
	pad_y:        f32,
	atlas_w:      u32,
	atlas_h:      u32,
	bg_opacity:   f32,
	cell_opacity: f32,
	time:         f32,
	frame_index:  u32,
	_reserved:    [2]u32,
}
#assert(size_of(Terminal_Uniforms) == 64)

// Instance_Record: Canonical 64-byte quad instance record for Terminal Strategy A.
// Eliminates CPU formatting overhead, directly uploadable to MTLBuffer / GPU storage buffer.
Instance_Record :: struct {
	pos_size: [4]f32, // [x, y, cell_w, cell_h] in target coordinates
	uv_rect:  [4]f32, // [u0, v0, u1, v1] normalized atlas UV coordinates
	fg_color: [4]f32, // [r, g, b, a] foreground color (sRGB floats 0..1)
	bg_color: [4]f32, // [r, g, b, a] background color (sRGB floats 0..1)
}
#assert(size_of(Instance_Record) == 64)
