package state_sync_tests

// OSC 8403 program icon KGP image id travels from the core's Terminal to a
// viewer's via Ui_Hints tail bytes without breaking older shorter tails.

import "core:encoding/base64"
import "core:fmt"
import "core:testing"
import ss ".."
import cells "../cells"
import wire "../wire"
import terminal "../../vt"
import extension "../../vt/extension"

@(test)
test_icon_image_reaches_the_viewer :: proc(t: ^testing.T) {
	r := rig_open(t, 4, 20)
	defer rig_close(r)
	terminal.terminal_register_extension(&r.term, extension.kitty_graphics_extension_make())

	viewer: terminal.Terminal
	terminal.terminal_init(&viewer, 4, 20)
	defer terminal.terminal_destroy(&viewer)
	cm: cells.Cell_Mirror
	cells.cells_init(&cm, &viewer)
	defer cells.cells_destroy(&cm)

	deliver :: proc(t: ^testing.T, r: ^Rig, cm: ^cells.Cell_Mirror) -> (ss.Frame, bool) {
		f, ok := rig_pump(t, r)
		if !ok do return {}, false
		bytes := make([dynamic]u8, context.temp_allocator)
		wire.encode_frame(&f, &bytes)
		back: ss.Frame
		if !testing.expect(t, wire.decode_frame(bytes[:], &back, context.temp_allocator), "frame decodes") do return {}, false
		return back, testing.expect_value(t, cells.cells_apply(cm, &back), ss.Error.None)
	}

	if _, ok := deliver(t, r, &cm); !ok do return

	px: [16]u8 = {255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255}
	enc := base64.encode(px[:], allocator = context.temp_allocator)
	rig_feed(r, fmt.tprintf("\x1b_Ga=t,i=7,f=32,s=2,v=2,q=2;%s\x1b\\", enc))
	rig_feed(r, "\x1b]8403;1;S;7\x1b\\")

	f, ok := deliver(t, r, &cm)
	if !ok do return
	h, has := f.hints.?
	testing.expect(t, has, "an icon change sends HINTS")
	testing.expect_value(t, h.icon_image, u32(7))
	testing.expect_value(t, viewer.icon_image_id, u32(7))

	rig_feed(r, "\x1b]8403;1;C\x1b\\")
	if _, ok2 := deliver(t, r, &cm); !ok2 do return
	testing.expect_value(t, viewer.icon_image_id, u32(0))
}

@(test)
test_icon_image_short_tail_defaults_zero :: proc(t: ^testing.T) {
	f := ss.Frame{seq = 1, base_seq = 0, epoch = 1, hints = ss.Ui_Hints{progress = {state = 1, value = 50}, icon_image = 7}}
	bytes := make([dynamic]u8, context.temp_allocator)
	wire.encode_frame(&f, &bytes)

	// Truncate the 4-byte icon_image tail inside REC_HINTS (last record).
	// Record layout: u8 kind + u32 len + body.
	raw := bytes[:]
	off := 0
	for off + 5 <= len(raw) {
		kind := raw[off]
		rec_len := int(raw[off + 1]) | int(raw[off + 2]) << 8 | int(raw[off + 3]) << 16 | int(raw[off + 4]) << 24
		if kind == wire.REC_HINTS && rec_len >= 4 {
			new_len := rec_len - 4
			short := make([dynamic]u8, context.temp_allocator)
			append(&short, ..raw[:off + 1])
			append(&short, u8(new_len), u8(new_len >> 8), u8(new_len >> 16), u8(new_len >> 24))
			append(&short, ..raw[off + 5:off + 5 + new_len])
			back: ss.Frame
			testing.expect(t, wire.decode_frame(short[:], &back, context.temp_allocator), "short hints frame decodes")
			h, has := back.hints.?
			testing.expect(t, has, "hints present")
			testing.expect_value(t, h.progress, ss.Progress{state = 1, value = 50})
			testing.expect_value(t, h.icon_image, u32(0))
			return
		}
		off += 5 + rec_len
	}
	testing.expect(t, false, "REC_HINTS record not found")
}
