package term

// Tests for OSC 8403 + KGP program icon copying, store lifecycle, and routing.

import "core:encoding/base64"
import "core:fmt"
import "core:os"
import "core:testing"
import contract "../../../packages/composer/backend"
import gui "../../../packages/gui"
import hl "../../../packages/headless"
import core_terminal "../../../packages/vt"
import mux_feat "../../features/multiplexer"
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

@(test)
test_builtin_icon_match_and_rasterize :: proc(t: ^testing.T) {
	// Empty / unknown -> .None (tier 4).
	testing.expect_value(t, builtin_icon_match_name(""), Builtin_Icon_Kind.None)
	testing.expect_value(t, builtin_icon_match_name("my-custom-tool"), Builtin_Icon_Kind.None)
	testing.expect_value(t, builtin_icon_kind("", ""), Builtin_Icon_Kind.None)

	// Case-insensitive and wrapped process names.
	testing.expect_value(t, builtin_icon_kind("", "NVIM"), Builtin_Icon_Kind.Neovim)
	testing.expect_value(t, builtin_icon_kind("", "vim"), Builtin_Icon_Kind.Vim)
	testing.expect_value(t, builtin_icon_kind("", ".claude-wrapped"), Builtin_Icon_Kind.Claude)
	testing.expect_value(t, builtin_icon_kind("claude-code", "zsh"), Builtin_Icon_Kind.Claude)
	testing.expect_value(t, builtin_icon_kind("unknown-app", "python3"), Builtin_Icon_Kind.Python)
	testing.expect_value(t, builtin_icon_kind("", "python3.12"), Builtin_Icon_Kind.Python)
	testing.expect_value(t, builtin_icon_kind("", "git"), Builtin_Icon_Kind.Git)
	testing.expect_value(t, builtin_icon_kind("", "node"), Builtin_Icon_Kind.Node)
	testing.expect_value(t, builtin_icon_kind("", "go"), Builtin_Icon_Kind.Go)
	testing.expect_value(t, builtin_icon_kind("", "cargo"), Builtin_Icon_Kind.Rust)
	testing.expect_value(t, builtin_icon_kind("", "make"), Builtin_Icon_Kind.Make)
	testing.expect_value(t, builtin_icon_kind("", "docker"), Builtin_Icon_Kind.Docker)
	testing.expect_value(t, builtin_icon_kind("", "ssh"), Builtin_Icon_Kind.SSH)
	testing.expect_value(t, builtin_icon_kind("", "tmux"), Builtin_Icon_Kind.Tmux)
	// Shells stay tier 4 (no built-in icon) unless overridden by user pick or OSC 8403.
	testing.expect_value(t, builtin_icon_kind("", "zsh"), Builtin_Icon_Kind.None)
	testing.expect_value(t, builtin_icon_kind("", "bash"), Builtin_Icon_Kind.None)
	// Unrelated programs must never borrow another brand's logo (e.g. agy != claude).
	for unrelated in ([?]string{"agy", "antigravity", "codex", "opencode", "aider", "bun", "deno", "helix", "hx", "emacs", "nano", "htop", "btop", "zellij", "kubectl", "podman"}) {
		testing.expect_value(t, builtin_icon_kind("", unrelated), Builtin_Icon_Kind.None)
		testing.expect_value(t, builtin_icon_kind(unrelated, "zsh"), Builtin_Icon_Kind.None)
	}

	// Embedded PNG decode validation & premultiplied invariant for every built-in kind.
	dst: [ICON_BYTES]u8
	testing.expect(t, !builtin_icon_rasterize(.None, dst[:]), "reject .None")
	testing.expect(t, !builtin_icon_rasterize(.Neovim, dst[:16]), "reject short dst")

	for k in Builtin_Icon_Kind {
		if k == .None do continue
		testing.expect(t, builtin_icon_rasterize(k, dst[:]), "embedded png decodes")
		first := [4]u8{dst[0], dst[1], dst[2], dst[3]}
		has_variation := false
		opaque := 0
		for i := 0; i < len(dst); i += 4 {
			r, g, b, a := dst[i], dst[i + 1], dst[i + 2], dst[i + 3]
			testing.expect(t, r <= a && g <= a && b <= a, "premultiplied invariant")
			px := [4]u8{r, g, b, a}
			if px != first do has_variation = true
			if a == 255 do opaque += 1
		}
		// A solid logo on a transparent background: nothing in the corners.
		side := int(ICON_SIZE)
		for corner in ([4]int{0, side - 1, side * (side - 1), side * side - 1}) do testing.expectf(t, dst[corner * 4 + 3] == 0, "%v: corner %d is not transparent", k, corner)
		testing.expectf(t, opaque > side * side / 8, "%v: only %d opaque pixels", k, opaque)
		testing.expect(t, has_variation, "icon has non-uniform artwork pixels")
	}
}

@(test)
test_user_icon_config_and_four_tier_priority :: proc(t: ^testing.T) {
	mock: _Icon_Gpu_Mock
	_icon_mock_install(&mock)
	defer _icon_mock_restore(&mock)

	// Config validation & JSON5 parsing.
	ucfg: User_Icon_Config
	testing.expect(t, !user_icon_set(&ucfg, "", "/tmp/x.png"), "reject empty prog")
	testing.expect(t, !user_icon_set(&ucfg, "nvim", ""), "reject empty path")
	bad_utf8 := [?]u8{0xFF, 0xFE}
	testing.expect(t, !user_icon_set(&ucfg, "nvim", string(bad_utf8[:])), "reject invalid utf8")
	testing.expect(t, user_icon_set(&ucfg, "NVIM", "/tmp/a.png"), "set uppercase")
	p, ok := user_icon_path_for(&ucfg, "nvim")
	testing.expect(t, ok && p == "/tmp/a.png", "case-insensitive lookup")
	testing.expect(t, user_icon_remove(&ucfg, "nvim"), "remove")
	_, ok = user_icon_path_for(&ucfg, "nvim")
	testing.expect(t, !ok, "removed entry gone")

	// Write a valid 1x1 PNG fixture to a PID-scoped temp file.
	tmp_path := fmt.tprintf("/tmp/term-icon-test-%d.png", os.get_pid())
	defer os.remove(tmp_path)
	valid_png := [?]u8{
		0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
		0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
		0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
		0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89,
		0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41, 0x54,
		0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00, 0x05,
		0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4,
		0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44,
		0xAE, 0x42, 0x60, 0x82,
	}
	werr := os.write_entire_file(tmp_path, valid_png[:])
	testing.expect(t, werr == nil, "write png fixture")

	// Reject invalid files cleanly.
	dst: [ICON_BYTES]u8
	testing.expect(t, !user_icon_load_file("/tmp/term-icon-missing-file-xyz.png", dst[:]), "reject missing")
	testing.expect(t, !user_icon_load_file("/tmp", dst[:]), "reject dir")
	testing.expect(t, user_icon_load_file(tmp_path, dst[:]), "load valid png")

	bad_path := fmt.tprintf("/tmp/term-icon-bad-%d.png", os.get_pid())
	defer os.remove(bad_path)
	_ = os.write_entire_file(bad_path, []u8{1, 2, 3, 4})
	testing.expect(t, !user_icon_load_file(bad_path, dst[:]), "reject corrupt png")

	// JSON5 config round-trip into program_icons_cfg.
	cfg_src := fmt.tprintf(`{{ program_icons: {{ "nvim": "%s" }} }}`, tmp_path)
	parsed: App_Config
	pok := config_parse_json5(&parsed, transmute([]u8)cfg_src)
	testing.expect(t, pok, "parse json5")
	testing.expect(t, parsed.program_icons == nil, "temp map cleared")
	got_path, got_ok := user_icon_path_for(&parsed.program_icons_cfg, "nvim")
	testing.expect(t, got_ok && got_path == tmp_path, "parsed path stored")

	// 4-tier priority check on a live session.
	sess: sess_feat.Terminal_Session
	core_terminal.terminal_init(&sess.term, 8, 40)
	defer core_terminal.terminal_destroy(&sess.term)
	core_terminal.terminal_register_extension(&sess.term, extension.kitty_graphics_extension_make())
	sess.core = {has = true, state = .Running, finish_seq = 1}

	store: Program_Icon_Store
	testing.expect(t, program_icon_store_init(&store, contract.Gpu_Device(rawptr(uintptr(1))), contract.Gpu_Queue(rawptr(uintptr(2)))), "init")
	defer program_icon_store_destroy(&store)

	// Tier 4: no app/proc, no OSC, no user pick.
	testing.expect_value(t, program_icon_ref(&store, &sess), gui.Image_Ref{})

	// Tier 3: built-in icon for "nvim".
	copy(sess.program_status.app_buf[:], "nvim")
	sess.program_status.app_len = len("nvim")
	writes_before := mock.writes
	ref_builtin := program_icon_ref(&store, &sess)
	testing.expect_value(t, ref_builtin.key, ICON_KEY_BIT | (BUILTIN_ICON_KEY_BASE + u64(Builtin_Icon_Kind.Neovim)))
	testing.expect_value(t, mock.writes, writes_before + 1)
	// Second lookup reuses cached GPU texture (no extra write).
	testing.expect_value(t, program_icon_ref(&store, &sess), ref_builtin)
	testing.expect_value(t, mock.writes, writes_before + 1)
	view_b, ok_b := program_icon_resolve(&store, ref_builtin)
	testing.expect(t, ok_b && view_b != nil, "resolve builtin")

	// Tier 2: OSC 8403 + KGP overrides Tier 3.
	px: [4]u8 = {255, 0, 0, 255}
	enc := base64.encode(px[:], allocator = context.temp_allocator)
	core_terminal.terminal_feed_string(&sess.term, fmt.tprintf("\x1b_Ga=t,i=9,f=32,s=1,v=1,q=2;%s\x1b\\", enc))
	core_terminal.terminal_feed_string(&sess.term, "\x1b]8403;1;S;9\x1b\\")
	testing.expect(t, program_icon_sync(&store, &sess), "sync osc")
	ref_osc := program_icon_ref(&store, &sess)
	osc_idx := ref_osc.key & ~ICON_KEY_BIT
	testing.expect(t, osc_idx >= 1 && osc_idx <= PROGRAM_ICON_CAP, "osc overrides builtin")

	// Tier 1: user pick overrides Tier 2 and Tier 3.
	testing.expect(t, program_icon_sync_user_config(&store, &parsed.program_icons_cfg), "load user cfg")
	ref_user := program_icon_ref(&store, &sess)
	testing.expect_value(t, ref_user.key, ICON_KEY_BIT | USER_ICON_KEY_BASE)
	view_u, ok_u := program_icon_resolve(&store, ref_user)
	testing.expect(t, ok_u && view_u != nil, "resolve user icon")

	// Unchanged config does zero reloads.
	writes_u := mock.writes
	testing.expect(t, !program_icon_sync_user_config(&store, &parsed.program_icons_cfg), "unchanged cfg skipped")
	testing.expect_value(t, mock.writes, writes_u)

	// Force reload bumps version and rejects old ref.
	testing.expect(t, program_icon_sync_user_config(&store, &parsed.program_icons_cfg, force = true), "force reload")
	ref_user2 := program_icon_ref(&store, &sess)
	testing.expect(t, ref_user2.version > ref_user.version, "user version bumped")
	_, ok_stale := program_icon_resolve(&store, ref_user)
	testing.expect(t, !ok_stale, "stale user ref rejected")

	// Removing user override falls back cleanly to live Tier 2 OSC icon.
	empty_cfg: User_Icon_Config
	testing.expect(t, program_icon_sync_user_config(&store, &empty_cfg), "clear user cfg")
	testing.expect_value(t, program_icon_ref(&store, &sess), ref_osc)

	// Clearing OSC icon falls back cleanly to Tier 3 built-in icon.
	core_terminal.terminal_feed_string(&sess.term, "\x1b]8403;1;C\x1b\\")
	testing.expect(t, program_icon_sync(&store, &sess), "clear osc")
	testing.expect_value(t, program_icon_ref(&store, &sess), ref_builtin)
}

// _cmd_shows reports whether c shows text: written, or one letter drawn as its icon.
_cmd_shows :: proc(c: gui.Cmd, text: string) -> bool {
	if c.kind == .Text do return c.text == text
	if c.kind != .Image || len(text) != 1 do return false
	index, ok := letter_icon_index(rune(text[0]))
	return ok && c.image.key == ICON_KEY_BIT | (LETTER_ICON_KEY_BASE + u64(index))
}

@(test)
test_letter_icons :: proc(t: ^testing.T) {
	mock: _Icon_Gpu_Mock
	_icon_mock_install(&mock)
	defer _icon_mock_restore(&mock)
	store: Program_Icon_Store
	testing.expect(t, program_icon_store_init(&store, contract.Gpu_Device(rawptr(uintptr(1))), contract.Gpu_Queue(rawptr(uintptr(2)))))

	LETTERS :: "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"
	dst: [ICON_BYTES]u8
	seen: map[u64]bool
	seen.allocator = context.temp_allocator
	for letter in LETTERS {
		index, _ := letter_icon_index(letter)
		testing.expectf(t, letter_icon_rasterize(index, dst[:]), "%v decodes", letter)
		side := int(ICON_SIZE)
		opaque := 0
		for i := 3; i < len(dst); i += 4 do if dst[i] == 255 do opaque += 1
		testing.expectf(t, opaque > side * side / 8, "%v: only %d opaque pixels", letter, opaque)
		for corner in ([4]int{0, side - 1, side * (side - 1), side * side - 1}) do testing.expectf(t, dst[corner * 4 + 3] == 0, "%v: corner %d is not transparent", letter, corner)

		ref := program_icon_letter_ref(&store, letter)
		view, ok := program_icon_resolve(&store, ref)
		testing.expectf(t, ok && view != nil && !seen[ref.key], "%v has a picture of its own", letter)
		seen[ref.key] = true
	}
	testing.expect_value(t, mock.writes, LETTER_ICON_COUNT)
	_ = program_icon_letter_ref(&store, 'H')
	testing.expect_value(t, mock.writes, LETTER_ICON_COUNT) // uploaded once

	for letter in ([?]rune{'É', 'a', '>', '漢', 0}) do testing.expect_value(t, program_icon_letter_ref(&store, letter), gui.Image_Ref{})
	_, past := program_icon_resolve(&store, {key = ICON_KEY_BIT | (LETTER_ICON_KEY_BASE + LETTER_ICON_COUNT), version = 1})
	testing.expect(t, !past, "a key past the last letter is rejected")
	testing.expect(t, !letter_icon_rasterize(LETTER_ICON_COUNT, dst[:]) && !letter_icon_rasterize(-1, dst[:]), "and its index")

	program_icon_store_destroy(&store)
	testing.expect_value(t, mock.destroyed, LETTER_ICON_COUNT)
}

@(test)
test_program_avatar_is_the_programs_not_the_titles :: proc(t: ^testing.T) {
	mock: _Icon_Gpu_Mock
	_icon_mock_install(&mock)
	defer _icon_mock_restore(&mock)
	store: Program_Icon_Store
	testing.expect(t, program_icon_store_init(&store, contract.Gpu_Device(rawptr(uintptr(1))), contract.Gpu_Queue(rawptr(uintptr(2)))))
	defer program_icon_store_destroy(&store)

	sess := sess_feat.session_create({cols = 80, rows = 24}, 0, {})
	defer sess_feat.session_destroy(sess)
	TITLE :: "monitor"
	pane := mux_feat.Pane_Entry{session = sess}
	pane.popup.title_len = copy(pane.popup.title_buf[:], TITLE)
	shell := program_icon_builtin_ref(&store, .Shell)

	Case :: struct {process: string, image: gui.Image_Ref, letter: rune}
	for c in ([?]Case{
		{"zsh", shell, '>'},
		{"helix", program_icon_letter_ref(&store, 'H'), 'H'},
		{"7z", program_icon_letter_ref(&store, '7'), '7'},
		{"élan", {}, 'É'}, // no letter icon: the flat tile
		{"nvim", program_icon_builtin_ref(&store, .Neovim), 0},
	}) {
		hl.session_set_info(sess, 10, 11, c.process, "/src")
		avatar := popup_avatar(&store, &pane, 0)
		testing.expectf(t, avatar.image == c.image, "%s: image %v, want %v", c.process, avatar.image, c.image)
		testing.expectf(t, avatar.tile.letter == c.letter, "%s: letter %v, want %v", c.process, avatar.tile.letter, c.letter)
		testing.expect_value(t, program_avatar(&store, sess), avatar)

		// A background session of the same program looks the same.
		e: sess_feat.Detached_Session_Entry
		e.process.len = copy(e.process.buf[:], c.process)
		e.title.len = copy(e.title.buf[:], TITLE)
		testing.expect_value(t, program_avatar_detached(&store, &e), avatar)
	}

	// A popup that a shell's program draws itself has its own title's letter, not the prompt icon.
	hl.session_set_info(sess, 10, 11, "zsh", "/src")
	core_terminal.terminal_feed_string(&sess.term, fmt.tprintf("\x1b]8400;3;7;20;6;0;0;0;5;0;0;%s\x1b\\", base64.encode(transmute([]u8)string("logs"), allocator = context.temp_allocator)))
	surface := popup_avatar(&store, &pane, 7)
	testing.expect_value(t, surface.image, program_icon_letter_ref(&store, 'L'))
	testing.expect_value(t, surface.tile.letter, 'L')

	// Each picture asks for its own frame.
	testing.expect(t, program_avatar_hash({tile = {letter = 'H'}}) != program_avatar_hash({tile = {letter = 'L'}}), "letters")
	testing.expect(t, program_avatar_hash({image = shell}) != program_avatar_hash({tile = {letter = '>'}}), "image and letter")

	// Without a GPU a shell still has a picture.
	no_gpu := program_avatar(nil, sess)
	testing.expect(t, no_gpu.image.key == 0 && no_gpu.tile.letter == '>', "the prompt tile")
}
