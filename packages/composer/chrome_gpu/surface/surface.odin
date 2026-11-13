package surface

// Strategy 1: Cached Surface for Chrome UI Pillar.
//
// Retains static UI chrome elements (tab bar, status bar, dividers) in a dedicated
// off-screen GPU texture. Cross-frame blits skip re-rasterizing static chrome,
// achieving zero-redraw GPU overhead during steady-state terminal operation.
//
// The off-screen texture is created lazily on first fallback use
// (chrome_surface_ensure_texture) — it is NOT allocated at init time. The app
// (chrome_view_encode) always renders into a caller-provided target view, so this
// avoids burning full-window GPU memory when the surface only carries dirty-flag
// bookkeeping. Only the nil-target fallback in chrome_renderer_encode materializes
// the texture.
//
// Invariant: ZERO Horizontal Dependencies.

import contract "../../../../src/core/render/contract"

Chrome_Surface :: struct {
	texture:  contract.Gpu_Texture,
	view:     contract.Gpu_TextureView,
	width:    u32,
	height:   u32,
	format:   contract.Gpu_Format,
	is_dirty: bool,
}

// chrome_surface_init records the surface dimensions, format and device needs and
// marks it dirty, but does NOT allocate the off-screen texture. The texture is
// created lazily on first use by chrome_surface_ensure_texture.
chrome_surface_init :: proc(
	s: ^Chrome_Surface,
	device: contract.Gpu_Device,
	width, height: u32,
	format: contract.Gpu_Format,
) -> bool {
	if s == nil || rawptr(device) == nil do return false

	s.width = max(width, 1)
	s.height = max(height, 1)
	s.format = format
	s.is_dirty = true
	return true
}

// chrome_surface_ensure_texture lazily creates the off-screen texture and view at
// the current width/height/format if they are missing. Returns true when a texture
// exists (either already present or newly created).
chrome_surface_ensure_texture :: proc(s: ^Chrome_Surface, device: contract.Gpu_Device) -> bool {
	if s == nil || rawptr(device) == nil do return false
	if rawptr(s.texture) != nil do return true

	usage := contract.Gpu_Texture_Usage.Render_Attach |
	         contract.Gpu_Texture_Usage.Texture_Binding |
	         contract.Gpu_Texture_Usage.Copy_Src |
	         contract.Gpu_Texture_Usage.Copy_Dst

	s.texture = contract.create_texture(device, s.width, s.height, s.format, usage)
	if rawptr(s.texture) == nil do return false

	s.view = contract.create_texture_view(s.texture)
	if rawptr(s.view) == nil {
		contract.destroy_texture(s.texture)
		s.texture = contract.Gpu_Texture(nil)
		return false
	}

	return true
}

@(private = "file")
_release_texture :: proc(s: ^Chrome_Surface) {
	if rawptr(s.view) != nil {
		contract.destroy_texture_view(s.view)
		s.view = contract.Gpu_TextureView(nil)
	}
	if rawptr(s.texture) != nil {
		contract.destroy_texture(s.texture)
		s.texture = contract.Gpu_Texture(nil)
	}
}

// chrome_surface_destroy releases GPU resources (safe when no texture exists).
chrome_surface_destroy :: proc(s: ^Chrome_Surface) {
	if s == nil do return
	_release_texture(s)
	s.width = 0
	s.height = 0
	s.is_dirty = false
}

// chrome_surface_resize updates dimensions lazily: unchanged dimensions are a no-op.
// Otherwise any existing texture is destroyed and the next ensure recreates it at
// the new size. The surface stays dirty after a resize.
chrome_surface_resize :: proc(
	s: ^Chrome_Surface,
	device: contract.Gpu_Device,
	width, height: u32,
	format: contract.Gpu_Format,
) -> bool {
	if s == nil do return false
	if s.width == width && s.height == height do return true

	_release_texture(s)

	s.width = max(width, 1)
	s.height = max(height, 1)
	s.format = format
	s.is_dirty = true
	return true
}

// chrome_surface_mark_dirty flags that the cached surface requires redraw.
chrome_surface_mark_dirty :: proc(s: ^Chrome_Surface, dirty: bool = true) {
	if s != nil {
		s.is_dirty = dirty
	}
}

// chrome_surface_is_dirty checks if the surface needs re-rendering.
chrome_surface_is_dirty :: proc(s: ^Chrome_Surface) -> bool {
	return s != nil && s.is_dirty
}
