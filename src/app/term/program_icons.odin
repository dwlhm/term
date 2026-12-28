package term

// Program icons (chrome-on-demand 9r, OSC 8403 + KGP):
// When a program pins an unplaced KGP image as its icon via OSC 8403, the
// viewer copies its first frame into a fixed 64x64 premultiplied RGBA GPU
// texture owned by Program_Icon_Store. The copy persists even if KGP later
// evicts or deletes the image id while the program is still running, and is
// released when the program clears the icon, resets the terminal, or exits.
//
// Invariants:
// 1. At most PROGRAM_ICON_CAP slots of ICON_SIZE x ICON_SIZE RGBA8 = 512 KiB.
// 2. Zero heap allocations in steady state (stack/slot staging buffer).
// 3. Untrusted KGP dimensions and buffer lengths are validated via kitty_dims_valid.
// 4. Keys use ICON_KEY_BIT so gui_host_resolve_image routes them apart from tab snapshots.

import contract "../../../packages/composer/backend"
import gui "../../../packages/gui"
import core_terminal "../../../packages/vt"
import extension "../../../packages/vt/extension"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"

ICON_KEY_BIT     :: u64(1) << 63
ICON_SIZE        :: u32(64)
ICON_BYTES       :: int(ICON_SIZE * ICON_SIZE * 4)
PROGRAM_ICON_CAP :: 32

@(private = "file")
ICON_WHOLE_UV :: [4]f32{0, 0, 1, 1}

Program_Icon_Slot :: struct {
	sess:          ^sess_feat.Terminal_Session,
	active:        bool, // true while texture/view hold a live icon copy
	released:      bool, // true after exit released (image_id, image_version) so it is not re-copied
	image_id:      u32,
	image_version: u64,
	finish_seq:    u32,
	icon_version:  u32, // monotonic per store; matches gui.Image_Ref.version
	last_seen:     u64, // sweep mark during program_icon_sync_mux
	texture:       contract.Gpu_Texture,
	view:          contract.Gpu_TextureView,
}

Program_Icon_Store :: struct {
	device:       contract.Gpu_Device,
	queue:        contract.Gpu_Queue,
	slots:        [PROGRAM_ICON_CAP]Program_Icon_Slot,
	staging:      [ICON_BYTES]u8,
	next_version: u32,
	sync_gen:     u64,
	available:    bool,
}

program_icon_store_init :: proc(s: ^Program_Icon_Store, device: contract.Gpu_Device, queue: contract.Gpu_Queue) -> bool {
	if s == nil || rawptr(device) == nil || rawptr(queue) == nil do return false
	s^ = {
		device       = device,
		queue        = queue,
		next_version = 1,
		available    = true,
	}
	return true
}

program_icon_store_destroy :: proc(s: ^Program_Icon_Store) {
	if s == nil do return
	for &slot in s.slots do _icon_slot_free_gpu(&slot)
	s^ = {}
}

// icon_copy_square_premul validates src geometry/length, center-crops to the
// largest square, and box-average downsamples into dst as ICON_SIZE x ICON_SIZE
// premultiplied RGBA8. Zero allocations.
icon_copy_square_premul :: proc(src_pixels: []u8, src_w, src_h, src_channels: int, dst: []u8) -> bool {
	if !extension.kitty_dims_valid(src_w, src_h) do return false
	if src_channels != 3 && src_channels != 4 do return false
	if len(dst) < ICON_BYTES do return false
	needed := u64(src_w) * u64(src_h) * u64(src_channels)
	if u64(len(src_pixels)) < needed do return false

	side := min(src_w, src_h)
	ox := (src_w - side) / 2
	oy := (src_h - side) / 2
	out_n := int(ICON_SIZE)

	for dy in 0 ..< out_n {
		sy0 := oy + (dy * side) / out_n
		sy1 := oy + ((dy + 1) * side) / out_n
		if sy1 <= sy0 do sy1 = min(oy + side, sy0 + 1)

		for dx in 0 ..< out_n {
			sx0 := ox + (dx * side) / out_n
			sx1 := ox + ((dx + 1) * side) / out_n
			if sx1 <= sx0 do sx1 = min(ox + side, sx0 + 1)

			acc_r, acc_g, acc_b, acc_a, count: u64
			for sy in sy0 ..< sy1 {
				row_off := sy * src_w * src_channels
				for sx in sx0 ..< sx1 {
					idx := row_off + sx * src_channels
					r := u64(src_pixels[idx])
					g := u64(src_pixels[idx + 1])
					b := u64(src_pixels[idx + 2])
					if src_channels == 4 {
						a := u64(src_pixels[idx + 3])
						acc_r += (r * a + 127) / 255
						acc_g += (g * a + 127) / 255
						acc_b += (b * a + 127) / 255
						acc_a += a
					} else {
						acc_r += r
						acc_g += g
						acc_b += b
						acc_a += 255
					}
					count += 1
				}
			}

			out_idx := (dy * out_n + dx) * 4
			half := count / 2
			dst[out_idx + 0] = u8(min((acc_r + half) / count, 255))
			dst[out_idx + 1] = u8(min((acc_g + half) / count, 255))
			dst[out_idx + 2] = u8(min((acc_b + half) / count, 255))
			dst[out_idx + 3] = u8(min((acc_a + half) / count, 255))
		}
	}
	return true
}

// program_icon_sync updates the icon slot for sess. Returns true if the
// visible icon ref changed (caller should invalidate the gui).
program_icon_sync :: proc(s: ^Program_Icon_Store, sess: ^sess_feat.Terminal_Session) -> (changed: bool) {
	if s == nil || !s.available || sess == nil do return false
	slot := _icon_slot_find(s, sess)
	alive, _ := sess_feat.session_is_alive(sess)
	icon_id := sess.term.icon_image_id

	// Dead session or explicitly cleared icon: release immediately.
	if !alive || icon_id == 0 {
		if slot != nil {
			was_active := slot.active
			_icon_slot_clear(slot)
			return was_active
		}
		return false
	}

	cur_seq := sess.core.finish_seq if sess.core.has else 0

	// Program finished and returned to shell prompt: drop the copied texture and
	// remember (icon_id, image_version) so we do not re-copy the same stale image.
	if slot != nil && slot.active && sess.core.has && cur_seq != slot.finish_seq {
		_icon_slot_free_gpu(slot)
		slot.active = false
		slot.released = true
		slot.finish_seq = cur_seq
		return true
	}

	ks := core_terminal.terminal_kitty_state(&sess.term)
	img := extension.kitty_graphics_get_image(rawptr(ks), icon_id) if ks != nil else nil

	// If KGP already evicted or deleted the image, keep the active copy we made.
	if img == nil {
		if slot != nil && slot.active && slot.image_id == icon_id do return false
		return false
	}

	// Already synced to this exact (image_id, version)?
	if slot != nil && slot.image_id == icon_id && slot.image_version == img.version {
		if slot.active || slot.released do return false
	}

	// First frame only (animated KGP images store composited RGBA frames).
	src_pixels: []u8
	src_w, src_h, src_ch: int
	if len(img.animation.frames) > 0 {
		fr := &img.animation.frames[0]
		src_pixels, src_w, src_h, src_ch = fr.pixels, fr.width, fr.height, 4
	} else {
		src_pixels, src_w, src_h, src_ch = img.pixels, img.width, img.height, img.channels
	}
	if !icon_copy_square_premul(src_pixels, src_w, src_h, src_ch, s.staging[:]) {
		return false
	}

	if slot == nil {
		slot = _icon_slot_alloc(s, sess)
		if slot == nil do return false
	}
	if rawptr(slot.texture) == nil {
		tex := contract.create_texture(s.device, ICON_SIZE, ICON_SIZE, .RGBA8_Unorm, .Copy_Dst | .Texture_Binding)
		if rawptr(tex) == nil do return false
		view := contract.create_texture_view(tex)
		if rawptr(view) == nil {
			contract.destroy_texture(tex)
			return false
		}
		slot.texture = tex
		slot.view = view
	}
	contract.write_texture(s.queue, slot.texture, s.staging[:], ICON_SIZE, ICON_SIZE)

	slot.sess = sess
	slot.active = true
	slot.released = false
	slot.image_id = icon_id
	slot.image_version = img.version
	slot.finish_seq = cur_seq
	slot.icon_version = s.next_version
	s.next_version = max(s.next_version + 1, 1) // never 0
	return true
}

// program_icon_sync_mux syncs every live session referenced by mux and releases
// slots for sessions no longer in mux. Returns true if any icon changed.
program_icon_sync_mux :: proc(s: ^Program_Icon_Store, mux: ^mux_feat.Multiplexer) -> (changed: bool) {
	if s == nil || !s.available do return false
	s.sync_gen += 1
	gen := s.sync_gen
	if mux != nil {
		for &pane in mux.panes {
			if pane.session == nil do continue
			if program_icon_sync(s, pane.session) do changed = true
			if slot := _icon_slot_find(s, pane.session); slot != nil do slot.last_seen = gen
		}
	}
	for &slot in s.slots {
		if slot.sess == nil || slot.last_seen == gen do continue
		if slot.active do changed = true
		_icon_slot_clear(&slot)
	}
	return changed
}

// program_icon_ref returns the gui.Image_Ref for sess's current copied icon, or
// zero if sess has no active icon.
program_icon_ref :: proc(s: ^Program_Icon_Store, sess: ^sess_feat.Terminal_Session) -> gui.Image_Ref {
	if s == nil || !s.available || sess == nil do return {}
	for &slot, i in s.slots {
		if slot.sess == sess && slot.active && rawptr(slot.view) != nil {
			return {
				key     = ICON_KEY_BIT | u64(i + 1),
				version = slot.icon_version,
				uv      = ICON_WHOLE_UV,
			}
		}
	}
	return {}
}

// program_icon_resolve returns the GPU texture view for an ICON_KEY_BIT ref.
program_icon_resolve :: proc(s: ^Program_Icon_Store, image: gui.Image_Ref) -> (view: contract.Gpu_TextureView, ok: bool) {
	if s == nil || !s.available || (image.key & ICON_KEY_BIT) == 0 do return nil, false
	raw_idx := image.key & ~ICON_KEY_BIT
	if raw_idx == 0 || raw_idx > u64(len(s.slots)) do return nil, false
	slot := &s.slots[int(raw_idx) - 1]
	if !slot.active || slot.icon_version != image.version || rawptr(slot.view) == nil {
		return nil, false
	}
	return slot.view, true
}

@(private = "file")
_icon_slot_find :: proc(s: ^Program_Icon_Store, sess: ^sess_feat.Terminal_Session) -> ^Program_Icon_Slot {
	for &slot in s.slots {
		if slot.sess == sess do return &slot
	}
	return nil
}

@(private = "file")
_icon_slot_alloc :: proc(s: ^Program_Icon_Store, sess: ^sess_feat.Terminal_Session) -> ^Program_Icon_Slot {
	for &slot in s.slots {
		if slot.sess == nil {
			slot.sess = sess
			return &slot
		}
	}
	// Recycle an inactive slot before dropping a live icon.
	for &slot in s.slots {
		if !slot.active {
			_icon_slot_clear(&slot)
			slot.sess = sess
			return &slot
		}
	}
	// All slots hold live icons: evict the oldest icon_version.
	oldest := 0
	for i in 1 ..< len(s.slots) {
		if s.slots[i].icon_version < s.slots[oldest].icon_version do oldest = i
	}
	_icon_slot_clear(&s.slots[oldest])
	s.slots[oldest].sess = sess
	return &s.slots[oldest]
}

@(private = "file")
_icon_slot_free_gpu :: proc(slot: ^Program_Icon_Slot) {
	if rawptr(slot.view) != nil {
		contract.destroy_texture_view(slot.view)
		slot.view = nil
	}
	if rawptr(slot.texture) != nil {
		contract.destroy_texture(slot.texture)
		slot.texture = nil
	}
}

@(private = "file")
_icon_slot_clear :: proc(slot: ^Program_Icon_Slot) {
	_icon_slot_free_gpu(slot)
	slot^ = {}
}
