package term

// Tests for OSC 8403 + KGP program icon copying, store lifecycle, and routing.

import "core:encoding/base64"
import "core:fmt"
import "core:testing"
import contract "../../../packages/composer/backend"
import gui "../../../packages/gui"
import core_terminal "../../../packages/vt"
import extension "../../../packages/vt/extension"
import sess_feat "../../features/session"

@(private = "file")
_Icon_Gpu_Mock :: struct {
	next_tex:     uintptr,
	next_view:    uintptr,
	writes:       int,
	destroyed:    int,
	last_pixel:   [4]u8,
	old_create:   type_of(contract.create_texture),
	old_view:     type_of(contract.create_texture_view),
	old_write:    type_of(contract.write_texture),
	old_dest_tex: type_of(contract.destroy_texture),
	old_dest_v:   type_of(contract.destroy_texture_view),
}

@(private = "file")
_g_icon_mock: ^_Icon_Gpu_Mock

@(private = "file")
_icon_mock_install :: proc(m: ^_Icon_Gpu_Mock) {
	m^ = {
		next_tex     = 0x100,
		next_view    = 0x200,
		old_create   = contract.create_texture,
		old_view     = contract.create_texture_view,
		old_write    = contract.write_texture,
		old_dest_tex = contract.destroy_texture,
		old_dest_v   = contract.destroy_texture_view,
	}
	_g_icon_mock = m
	contract.create_texture = proc(_: contract.Gpu_Device, _, _: u32, _: contract.Gpu_Format, _: contract.Gpu_Texture_Usage) -> contract.Gpu_Texture {
		_g_icon_mock.next_tex += 1
		return contract.Gpu_Texture(rawptr(_g_icon_mock.next_tex))
	}
	contract.create_texture_view = proc(_: contract.Gpu_Texture) -> contract.Gpu_TextureView {
		_g_icon_mock.next_view += 1
		return contract.Gpu_TextureView(rawptr(_g_icon_mock.next_view))
	}
	contract.write_texture = proc(_: contract.Gpu_Queue, _: contract.Gpu_Texture, data: []u8, _, _: u32) {
		_g_icon_mock.writes += 1
		if len(data) >= 4 {
			_g_icon_mock.last_pixel = {data[0], data[1], data[2], data[3]}
		}
	}
	contract.destroy_texture = proc(_: contract.Gpu_Texture) {
		_g_icon_mock.destroyed += 1
	}
	contract.destroy_texture_view = proc(_: contract.Gpu_TextureView) {}
}

@(private = "file")
_icon_mock_restore :: proc(m: ^_Icon_Gpu_Mock) {
	contract.create_texture = m.old_create
	contract.create_texture_view = m.old_view
	contract.write_texture = m.old_write
	contract.destroy_texture = m.old_dest_tex
	contract.destroy_texture_view = m.old_dest_v
	_g_icon_mock = nil
}

@(test)
test_icon_copy_square_premul :: proc(t: ^testing.T) {
	dst: [ICON_BYTES]u8

	// Invalid bounds rejected.
	rgb_small: [12]u8
	testing.expect(t, !icon_copy_square_premul(rgb_small[:], 0, 2, 3, dst[:]), "zero width")
	testing.expect(t, !icon_copy_square_premul(rgb_small[:], extension.KITTY_MAX_DIMENSION + 1, 2, 3, dst[:]), "oversized")
	testing.expect(t, !icon_copy_square_premul(rgb_small[:], 2, 2, 2, dst[:]), "bad channels")
	testing.expect(t, !icon_copy_square_premul(rgb_small[:4], 2, 2, 3, dst[:]), "short src")
	testing.expect(t, !icon_copy_square_premul(rgb_small[:], 2, 2, 3, dst[:10]), "short dst")

	// 4x2 RGB: left & right edges are red, middle 2x2 is green -> center crop keeps green only.
	src_rgb: [4 * 2 * 3]u8
	for y in 0 ..< 2 {
		for x in 0 ..< 4 {
			i := (y * 4 + x) * 3
			if x == 0 || x == 3 {
				src_rgb[i], src_rgb[i + 1], src_rgb[i + 2] = 255, 0, 0
			} else {
				src_rgb[i], src_rgb[i + 1], src_rgb[i + 2] = 0, 255, 0
			}
		}
	}
	testing.expect(t, icon_copy_square_premul(src_rgb[:], 4, 2, 3, dst[:]), "center crop rgb")
	testing.expect_value(t, [4]u8{dst[0], dst[1], dst[2], dst[3]}, [4]u8{0, 255, 0, 255})

	// 1x1 RGBA premultiplies alpha.
	src_rgba: [4]u8 = {200, 100, 0, 128}
	testing.expect(t, icon_copy_square_premul(src_rgba[:], 1, 1, 4, dst[:]), "premul rgba")
	testing.expect(t, dst[0] >= 99 && dst[0] <= 101, "r premul ~100")
	testing.expect(t, dst[1] >= 49 && dst[1] <= 51, "g premul ~50")
	testing.expect_value(t, dst[2], u8(0))
	testing.expect_value(t, dst[3], u8(128))
}

@(test)
test_program_icon_store_lifecycle_and_routing :: proc(t: ^testing.T) {
	mock: _Icon_Gpu_Mock
	_icon_mock_install(&mock)
	defer _icon_mock_restore(&mock)

	sess: sess_feat.Terminal_Session
	core_terminal.terminal_init(&sess.term, 8, 40)
	defer core_terminal.terminal_destroy(&sess.term)
	core_terminal.terminal_register_extension(&sess.term, extension.kitty_graphics_extension_make())
	sess.core = {has = true, state = .Running, finish_seq = 1}

	store: Program_Icon_Store
	testing.expect(t, program_icon_store_init(&store, contract.Gpu_Device(rawptr(uintptr(1))), contract.Gpu_Queue(rawptr(uintptr(2)))), "init")
	defer program_icon_store_destroy(&store)

	feed_rgba :: proc(sess: ^sess_feat.Terminal_Session, id: u32, r, g, b, a: u8) {
		px: [4]u8 = {r, g, b, a}
		enc := base64.encode(px[:], allocator = context.temp_allocator)
		core_terminal.terminal_feed_string(&sess.term, fmt.tprintf("\x1b_Ga=t,i=%d,f=32,s=1,v=1,q=2;%s\x1b\\", id, enc))
	}

	// Set icon 7 (red).
	feed_rgba(&sess, 7, 255, 0, 0, 255)
	core_terminal.terminal_feed_string(&sess.term, "\x1b]8403;1;S;7\x1b\\")
	testing.expect(t, program_icon_sync(&store, &sess), "initial copy")
	ref1 := program_icon_ref(&store, &sess)
	testing.expect(t, ref1.key & ICON_KEY_BIT != 0, "icon key bit set")
	testing.expect_value(t, mock.last_pixel, [4]u8{255, 0, 0, 255})

	// Deleting the KGP image while still running keeps the copied texture.
	core_terminal.terminal_feed_string(&sess.term, "\x1b_Ga=d,d=I,i=7,q=2\x1b\\")
	testing.expect(t, !program_icon_sync(&store, &sess), "keeps copy after KGP delete")
	testing.expect_value(t, program_icon_ref(&store, &sess), ref1)

	// Replacing image 7 with green bumps version and updates texture.
	feed_rgba(&sess, 7, 0, 255, 0, 255)
	testing.expect(t, program_icon_sync(&store, &sess), "new version replaces copy")
	ref2 := program_icon_ref(&store, &sess)
	testing.expect(t, ref2.version > ref1.version, "version bumped")
	testing.expect_value(t, mock.last_pixel, [4]u8{0, 255, 0, 255})

	// gui_host_resolve_image routes ICON_KEY_BIT and rejects stale version.
	h: Gui_Host_State
	h.icons = store
	view, ok := program_icon_resolve(&h.icons, ref2)
	testing.expect(t, ok && view != nil, "resolve current")
	testing.expect(t, gui_host_resolve_image(&h, ref2) == view, "host resolves icon")
	testing.expect(t, gui_host_resolve_image(&h, ref1) == nil, "host rejects stale icon version")
	// Clear h.icons so defer doesn't double-destroy store.
	h.icons = {}

	// Program exit (finish_seq change) releases the icon and does not re-copy stale image.
	sess.core.finish_seq = 2
	testing.expect(t, program_icon_sync(&store, &sess), "release on exit")
	testing.expect_value(t, program_icon_ref(&store, &sess), gui.Image_Ref{})
	testing.expect(t, !program_icon_sync(&store, &sess), "does not re-copy stale version after exit")
	testing.expect_value(t, program_icon_ref(&store, &sess), gui.Image_Ref{})

	// Fresh transmission of image 7 works again after exit.
	feed_rgba(&sess, 7, 0, 0, 255, 255)
	testing.expect(t, program_icon_sync(&store, &sess), "fresh run copies again")
	testing.expect_value(t, mock.last_pixel, [4]u8{0, 0, 255, 255})

	// Clear releases slot & texture.
	core_terminal.terminal_feed_string(&sess.term, "\x1b]8403;1;C\x1b\\")
	testing.expect(t, program_icon_sync(&store, &sess), "clear releases icon")
	testing.expect_value(t, program_icon_ref(&store, &sess), gui.Image_Ref{})
	testing.expect(t, mock.destroyed >= 2, "gpu textures freed on exit and clear")
}
