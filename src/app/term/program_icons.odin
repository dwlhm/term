package term

// Program icons (chrome-on-demand 9r):
// Resolves session icons in priority order:
//   1. User pick (config.json5 program_icons -> User_Icon_Slot)
//   2. OSC 8403 + KGP copied 64x64 texture (Program_Icon_Slot)
//   3. Built-in icon for common programs (Builtin_Icon_Slot)
//   4. None (empty gui.Image_Ref)
// What the chrome shows is a Program_Avatar: that icon, the prompt icon for a shell, or else the
// first letter of the program's name as an icon. Every place that names a program uses it.
//
// Invariants:
// 1. At most PROGRAM_ICON_CAP OSC slots, PROGRAM_ICON_CFG_MAX user slots,
//    BUILTIN_ICON_COUNT built-in slots and LETTER_ICON_COUNT letter slots, each 64x64
//    premultiplied RGBA8.
// 2. Zero heap allocations in steady state (stack/slot staging buffer).
// 3. Untrusted KGP dimensions and buffer lengths are validated via kitty_dims_valid.
// 4. Keys use ICON_KEY_BIT with disjoint ranges so gui_host_resolve_image routes
//    all icon tiers apart from tab snapshots and apart from each other.

import contract "../../../packages/composer/backend"
import gui "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import hl "../../../packages/headless"
import core_terminal "../../../packages/vt"
import extension "../../../packages/vt/extension"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"

ICON_KEY_BIT          :: u64(1) << 63
USER_ICON_KEY_BASE    :: u64(1024)
BUILTIN_ICON_KEY_BASE :: u64(2048)
LETTER_ICON_KEY_BASE  :: u64(4096)
ICON_SIZE             :: u32(64)
ICON_BYTES            :: int(ICON_SIZE * ICON_SIZE * 4)
PROGRAM_ICON_CAP      :: 32

@(private = "file")
ICON_WHOLE_UV :: [4]f32{0, 0, 1, 1}

User_Icon_Slot :: struct {
	name_buf:     [PROGRAM_ICON_NAME_BYTES]u8,
	name_len:     int,
	active:       bool,
	icon_version: u32,
	texture:      contract.Gpu_Texture,
	view:         contract.Gpu_TextureView,
}

Builtin_Icon_Slot :: struct {
	ready:   bool,
	texture: contract.Gpu_Texture,
	view:    contract.Gpu_TextureView,
}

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
	device:          contract.Gpu_Device,
	queue:           contract.Gpu_Queue,
	slots:           [PROGRAM_ICON_CAP]Program_Icon_Slot,
	user_slots:      [PROGRAM_ICON_CFG_MAX]User_Icon_Slot,
	user_count:      int,
	user_cfg_hash:   u64,
	user_cfg_loaded: bool,
	builtins:        [BUILTIN_ICON_COUNT]Builtin_Icon_Slot,
	letters:         [LETTER_ICON_COUNT]Builtin_Icon_Slot,
	staging:         [ICON_BYTES]u8,
	next_version:    u32,
	sync_gen:        u64,
	available:       bool,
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
	for &slot in s.user_slots do _user_slot_clear(&slot)
	for &slot in s.builtins do _builtin_slot_clear(&slot)
	for &slot in s.letters do _builtin_slot_clear(&slot)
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

// _user_cfg_hash hashes cfg's sorted (program, path) pairs (FNV-1a 64-bit).
@(private = "file")
_user_cfg_hash :: proc(cfg: ^User_Icon_Config) -> u64 {
	mix :: proc(h, v: u64) -> u64 { return (h ~ v) * 0x100000001B3 }
	h: u64 = 0xCBF29CE484222325
	if cfg == nil do return h
	h = mix(h, u64(cfg.count))
	for &entry in cfg.items[:cfg.count] {
		name := user_icon_entry_name(&entry)
		path := user_icon_entry_path(&entry)
		h = mix(h, u64(len(name)))
		for b in transmute([]u8)name do h = mix(h, u64(b))
		h = mix(h, u64(len(path)))
		for b in transmute([]u8)path do h = mix(h, u64(b))
	}
	return h
}

// program_icon_sync_user_config loads tier-1 user-picked icons from cfg when
// the config changed or force is true (e.g. explicit config reload). Zero I/O
// and zero allocations when cfg is unchanged.
program_icon_sync_user_config :: proc(s: ^Program_Icon_Store, cfg: ^User_Icon_Config, force := false) -> (changed: bool) {
	if s == nil || !s.available do return false
	hash := _user_cfg_hash(cfg)
	if !force && s.user_cfg_loaded && hash == s.user_cfg_hash do return false

	had_active := false
	for &slot in s.user_slots {
		if slot.active do had_active = true
		_user_slot_clear(&slot)
	}
	s.user_count = 0
	s.user_cfg_hash = hash
	s.user_cfg_loaded = true

	if cfg != nil {
		for &entry in cfg.items[:cfg.count] {
			if s.user_count >= len(s.user_slots) do break
			if !user_icon_load_file(user_icon_entry_path(&entry), s.staging[:]) do continue
			tex, view, ok := _upload_icon_texture(s, s.staging[:])
			if !ok do continue
			slot := &s.user_slots[s.user_count]
			slot.name_len = entry.name_len
			copy(slot.name_buf[:entry.name_len], entry.name_buf[:entry.name_len])
			slot.active = true
			slot.icon_version = s.next_version
			s.next_version = max(s.next_version + 1, 1)
			slot.texture = tex
			slot.view = view
			s.user_count += 1
			changed = true
		}
	}
	return changed || had_active
}

@(private = "file")
_user_slot_ref_for_name :: proc(s: ^Program_Icon_Store, name: string) -> (gui.Image_Ref, bool) {
	if s == nil || s.user_count == 0 || len(name) == 0 do return {}, false
	buf: [PROGRAM_ICON_NAME_BYTES]u8
	if len(name) > len(buf) do return {}, false
	low := icon_lower_ascii(name, buf[:])
	for &slot, i in s.user_slots[:s.user_count] {
		if !slot.active || rawptr(slot.view) == nil do continue
		if string(slot.name_buf[:slot.name_len]) == low {
			return {
				key     = ICON_KEY_BIT | (USER_ICON_KEY_BASE + u64(i)),
				version = slot.icon_version,
				uv      = ICON_WHOLE_UV,
			}, true
		}
	}
	return {}, false
}

// program_icon_builtin_ref lazily decodes and caches kind's 64x64 icon.
program_icon_builtin_ref :: proc(s: ^Program_Icon_Store, kind: Builtin_Icon_Kind) -> gui.Image_Ref {
	if s == nil || !s.available || kind == .None || int(kind) >= len(s.builtins) do return {}
	slot := &s.builtins[int(kind)]
	if !slot.ready && !(builtin_icon_rasterize(kind, s.staging[:]) && _builtin_slot_fill(s, slot)) do return {}
	return {key = ICON_KEY_BIT | (BUILTIN_ICON_KEY_BASE + u64(kind)), version = 1, uv = ICON_WHOLE_UV}
}

// program_icon_letter_ref is the icon of a digit or capital, made on first use like the built-in
// ones; {} for any other letter.
program_icon_letter_ref :: proc(s: ^Program_Icon_Store, letter: rune) -> gui.Image_Ref {
	if s == nil || !s.available do return {}
	index, ok := letter_icon_index(letter)
	if !ok do return {}
	slot := &s.letters[index]
	if !slot.ready && !(letter_icon_rasterize(index, s.staging[:]) && _builtin_slot_fill(s, slot)) do return {}
	return {key = ICON_KEY_BIT | (LETTER_ICON_KEY_BASE + u64(index)), version = 1, uv = ICON_WHOLE_UV}
}

// _builtin_slot_fill uploads the staging pixels into slot.
@(private = "file")
_builtin_slot_fill :: proc(s: ^Program_Icon_Store, slot: ^Builtin_Icon_Slot) -> bool {
	slot.texture, slot.view, slot.ready = _upload_icon_texture(s, s.staging[:])
	return slot.ready
}

// program_icon_preview_for_name returns the effective preview icon for a
// program name (tier 1 user pick if configured, else tier 3 built-in badge).
program_icon_preview_for_name :: proc(s: ^Program_Icon_Store, prog: string) -> gui.Image_Ref {
	if s == nil || !s.available || len(prog) == 0 do return {}
	if ref, ok := _user_slot_ref_for_name(s, prog); ok do return ref
	if kind := builtin_icon_kind("", prog); kind != .None {
		return program_icon_builtin_ref(s, kind)
	}
	return {}
}

// program_icon_osc_ref returns only the tier-2 OSC 8403 + KGP ref for sess.
program_icon_osc_ref :: proc(s: ^Program_Icon_Store, sess: ^sess_feat.Terminal_Session) -> gui.Image_Ref {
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

// program_icon_ref returns the resolved gui.Image_Ref for sess across all four
// tiers: (1) user pick, (2) OSC 8403 + KGP, (3) built-in badge, (4) none.
program_icon_ref :: proc(s: ^Program_Icon_Store, sess: ^sess_feat.Terminal_Session) -> gui.Image_Ref {
	if s == nil || !s.available || sess == nil do return {}
	app_id := extension.program_status_app(&sess.program_status)
	proc_buf: [128]u8
	proc_raw := hl.session_foreground_process(sess, proc_buf[:])
	proc_clean := hl.clean_process_name(proc_raw) if len(proc_raw) > 0 else ""

	// Tier 1: user-picked override.
	if s.user_count > 0 {
		if ref, ok := _user_slot_ref_for_name(s, app_id); ok do return ref
		if ref, ok := _user_slot_ref_for_name(s, proc_clean); ok do return ref
	}

	// Tier 2: OSC 8403 + KGP sent by the running program.
	if ref := program_icon_osc_ref(s, sess); ref.key != 0 do return ref

	// Tier 3: built-in icon for common programs.
	if kind := builtin_icon_kind(app_id, proc_raw); kind != .None {
		return program_icon_builtin_ref(s, kind)
	}

	// Tier 4: none.
	return {}
}

// Program_Avatar is the picture of a program in the chrome: image, or tile without one.
Program_Avatar :: struct {
	image:    gui.Image_Ref,
	tile:     gui_widgets.Letter_Tile,
	is_shell: bool, // only a prompt: no program to name
}

// program_avatar is the picture of what runs in sess.
program_avatar :: proc(s: ^Program_Icon_Store, sess: ^sess_feat.Terminal_Session) -> Program_Avatar {
	if sess == nil do return _avatar_without_icon(s, "", "")
	if image := program_icon_ref(s, sess); image.key != 0 do return {image = image}
	proc_buf: [128]u8
	return _avatar_without_icon(s, extension.program_status_app(&sess.program_status), hl.session_foreground_process(sess, proc_buf[:]))
}

// program_avatar_detached is the picture of a background session, of which only the name of its
// process is known here.
program_avatar_detached :: proc(s: ^Program_Icon_Store, e: ^sess_feat.Detached_Session_Entry) -> Program_Avatar {
	process := hl.clean_process_name(sess_feat.registry_text(&e.process))
	if image := program_icon_preview_for_name(s, process); image.key != 0 do return {image = image}
	return _avatar_without_icon(s, "", process)
}

// letter_avatar is the first letter of name: its icon, or a flat tile for a letter without one (É)
// and while pictures cannot be drawn. Empty for a blank name.
letter_avatar :: proc(s: ^Program_Icon_Store, name: string) -> Program_Avatar {
	letter := avatar_rune(name)
	if letter == 0 do return {}
	p := term_palette()
	return {
		image = program_icon_letter_ref(s, letter),
		tile  = {letter = letter, bg = term_color(p.popup_avatars[int(letter) % len(p.popup_avatars)]), fg = term_color(p.text_on_accent)},
	}
}

// program_avatar_hash covers what an avatar shows, for the hashes that ask for a frame.
program_avatar_hash :: proc "contextless" (a: Program_Avatar) -> u64 {
	return ((a.image.key * 31) ~ u64(a.image.version)) * 31 ~ u64(a.tile.letter)
}

// _avatar_without_icon is the letter of the program that named itself app or runs as process,
// or the prompt icon for a shell.
@(private = "file")
_avatar_without_icon :: proc(s: ^Program_Icon_Store, app, process: string) -> Program_Avatar {
	if avatar := letter_avatar(s, app); avatar.tile.letter != 0 do return avatar
	name := hl.clean_process_name(process)
	if name != "" && name != hl.LOGIN_PROCESS && !hl.is_shell_process(name) do return letter_avatar(s, name)
	p := term_palette()
	// The tile is for when pictures cannot be drawn.
	return {
		image    = program_icon_builtin_ref(s, .Shell),
		tile     = {letter = '>', bg = term_color(p.surface_hover), fg = term_color(p.text)},
		is_shell = true,
	}
}

// program_icon_resolve returns the GPU texture view for any ICON_KEY_BIT ref.
program_icon_resolve :: proc(s: ^Program_Icon_Store, image: gui.Image_Ref) -> (view: contract.Gpu_TextureView, ok: bool) {
	if s == nil || !s.available || (image.key & ICON_KEY_BIT) == 0 do return nil, false
	raw_idx := image.key & ~ICON_KEY_BIT
	if raw_idx >= LETTER_ICON_KEY_BASE {
		i := raw_idx - LETTER_ICON_KEY_BASE
		if i >= u64(len(s.letters)) || image.version != 1 || !s.letters[int(i)].ready do return nil, false
		return s.letters[int(i)].view, true
	}
	if raw_idx >= BUILTIN_ICON_KEY_BASE {
		k := raw_idx - BUILTIN_ICON_KEY_BASE
		if k == 0 || k >= u64(len(s.builtins)) || image.version != 1 do return nil, false
		slot := &s.builtins[int(k)]
		if !slot.ready || rawptr(slot.view) == nil do return nil, false
		return slot.view, true
	}
	if raw_idx >= USER_ICON_KEY_BASE {
		idx := raw_idx - USER_ICON_KEY_BASE
		if idx >= u64(s.user_count) do return nil, false
		slot := &s.user_slots[int(idx)]
		if !slot.active || slot.icon_version != image.version || rawptr(slot.view) == nil {
			return nil, false
		}
		return slot.view, true
	}
	if raw_idx == 0 || raw_idx > u64(len(s.slots)) do return nil, false
	slot := &s.slots[int(raw_idx) - 1]
	if !slot.active || slot.icon_version != image.version || rawptr(slot.view) == nil {
		return nil, false
	}
	return slot.view, true
}

@(private = "file")
_upload_icon_texture :: proc(s: ^Program_Icon_Store, pixels: []u8) -> (tex: contract.Gpu_Texture, view: contract.Gpu_TextureView, ok: bool) {
	if contract.create_texture == nil || contract.create_texture_view == nil || contract.write_texture == nil {
		return nil, nil, false
	}
	tex = contract.create_texture(s.device, ICON_SIZE, ICON_SIZE, .RGBA8_Unorm, .Copy_Dst | .Texture_Binding)
	if rawptr(tex) == nil do return nil, nil, false
	view = contract.create_texture_view(tex)
	if rawptr(view) == nil {
		contract.destroy_texture(tex)
		return nil, nil, false
	}
	contract.write_texture(s.queue, tex, pixels, ICON_SIZE, ICON_SIZE)
	return tex, view, true
}

@(private = "file")
_user_slot_clear :: proc(slot: ^User_Icon_Slot) {
	if rawptr(slot.view) != nil {
		contract.destroy_texture_view(slot.view)
		slot.view = nil
	}
	if rawptr(slot.texture) != nil {
		contract.destroy_texture(slot.texture)
		slot.texture = nil
	}
	slot^ = {}
}

@(private = "file")
_builtin_slot_clear :: proc(slot: ^Builtin_Icon_Slot) {
	if rawptr(slot.view) != nil {
		contract.destroy_texture_view(slot.view)
		slot.view = nil
	}
	if rawptr(slot.texture) != nil {
		contract.destroy_texture(slot.texture)
		slot.texture = nil
	}
	slot^ = {}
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
