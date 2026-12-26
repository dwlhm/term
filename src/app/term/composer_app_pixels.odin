package term

// Pixels of OSC 8400-bound images, uploaded in place into app composer layers.

import contract "../../../packages/composer/backend"
import composer "../../../packages/composer"
import extension "../../../packages/vt/extension"
import core_terminal "../../../packages/vt"
import sess_feat "../../features/session"

App_Pixel_Slot :: struct {
	key:           App_Layer_Key,
	image_id:      u32,
	version:       u64,
	texture:       contract.Gpu_Texture,
	layer_version: u32,
	dest:          [4]f32,
	uploaded:      bool,
}

// app_layer_fit_rect returns dest and source rectangles ([x, y, w, h], source
// in image pixels) for a bound image inside a layer's pixel rect.
app_layer_fit_rect :: proc(dest: [4]f32, img_w, img_h: int, fit: extension.Surface_Fit) -> (dst, src: [4]f32) {
	fw, fh := f32(img_w), f32(img_h)
	if fw <= 0 || fh <= 0 || dest[2] <= 0 || dest[3] <= 0 do return {}, {}
	switch fit {
	case .Contain:
		scale := min(dest[2] / fw, dest[3] / fh)
		w, h := fw * scale, fh * scale
		dst = {dest[0] + (dest[2] - w) / 2, dest[1] + (dest[3] - h) / 2, w, h}
		src = {0, 0, fw, fh}
	case .Cover:
		scale := max(dest[2] / fw, dest[3] / fh)
		w, h := min(fw, dest[2] / scale), min(fh, dest[3] / scale)
		dst = dest
		src = {(fw - w) / 2, (fh - h) / 2, w, h}
	case .Native:
		w, h := min(fw, dest[2]), min(fh, dest[3])
		dst = {dest[0], dest[1], w, h}
		src = {0, 0, w, h}
	case .Stretch:
		dst, src = dest, {0, 0, fw, fh}
	}
	return
}

_clear_fallbacks :: proc(wants: []App_Layer_Want) {
	for i in 0 ..< len(wants) {
		if sess := (^sess_feat.Terminal_Session)(wants[i].key.session); sess != nil {
			core_terminal.terminal_surface_clear_fallbacks(&sess.term)
		}
	}
}

// _mark_fallback_wants gives every unpromoted surface its fit rect so the
// existing Kitty renderer can draw it without a composer layer.
_mark_fallback_wants :: proc(wants: []App_Layer_Want) {
	for i in 0 ..< len(wants) {
		w := &wants[i]
		if !w.fallback do continue
		sess := (^sess_feat.Terminal_Session)(w.key.session)
		if sess == nil do continue
		s := core_terminal.terminal_surface_find(&sess.term, w.key.surface_id)
		if s == nil || s.image_id == 0 do continue
		img := extension.kitty_graphics_get_image(core_terminal.terminal_kitty_state(&sess.term), s.image_id)
		if img == nil do continue
		s.fallback_dest, s.fallback_src = app_layer_fit_rect(w.rect, img.width, img.height, s.fit)
		core_terminal.terminal_surface_mark_fallback(&sess.term, s.id)
	}
}

@(private = "file")
_reset_slot :: proc(slot: ^App_Pixel_Slot, key: App_Layer_Key) {
	slot^ = {}
	slot.key = key
}

@(private = "file")
_upload_crop :: proc(
	queue: contract.Gpu_Queue,
	texture: contract.Gpu_Texture,
	img: ^extension.Kitty_Image,
	src: [4]f32,
) -> bool {
	x, y := int(src[0]), int(src[1])
	w, h := int(src[2]), int(src[3])
	if x < 0 || y < 0 || w <= 0 || h <= 0 || x + w > img.width || y + h > img.height do return false
	if len(img.pixels) < img.width * img.height * 4 do return false
	pixels := make([]u8, w * h * 4, context.temp_allocator)
	for row in 0 ..< h {
		from := ((y + row) * img.width + x) * 4
		to := row * w * 4
		copy(pixels[to : to + w * 4], img.pixels[from : from + w * 4])
	}
	contract.write_texture(queue, texture, pixels, u32(w), u32(h))
	return true
}

// app_pixels_sync_slot uploads only a changed image version (or a reallocated
// texture) and sets the layer's blit rect from the surface's fit mode. It
// returns true only when the layer needs a new frame.
app_pixels_sync_slot :: proc(
	cv: ^Composer_View,
	slot: ^App_Pixel_Slot,
	l: ^composer.Composer_Layer,
	want: ^App_Layer_Want,
	visible: bool,
) -> bool {
	if cv == nil || slot == nil || l == nil || want == nil do return false
	if !_same_key(slot.key, want.key) do _reset_slot(slot, want.key)
	sess := (^sess_feat.Terminal_Session)(want.key.session)
	if sess == nil do return false
	s := core_terminal.terminal_surface_find(&sess.term, want.key.surface_id)
	if s == nil || s.image_id == 0 do return false
	ks := core_terminal.terminal_kitty_state(&sess.term)
	img := extension.kitty_graphics_get_image(ks, s.image_id)
	if img == nil || !extension.kitty_dims_valid(img.width, img.height) do return false

	dst, src := app_layer_fit_rect(want.rect, img.width, img.height, s.fit)
	l.dest_rect = composer.rect_make(dst[0], dst[1], dst[2], dst[3])
	if !visible do return false

	changed := !slot.uploaded || slot.version != img.version || slot.image_id != img.id ||
		slot.texture != l.texture || slot.layer_version != l.version
	if changed {
		if !_upload_crop(cv.pipe.queue, l.texture, img, src) do return false
		slot.version, slot.image_id = img.version, img.id
		slot.texture, slot.layer_version = l.texture, l.version
		slot.dest = dst
		slot.uploaded = true
		return true
	}
	if slot.dest != dst {
		slot.dest = dst
		return true
	}
	return false
}
