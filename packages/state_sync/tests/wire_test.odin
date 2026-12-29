package state_sync_tests

// SS23 (spec 2): every model message survives encode → decode unchanged,
// including kinds and tail fields a decoder does not know (ignored).

import "core:testing"
import ss ".."
import wire "../wire"
import ie "../../vt/input_encode"

// _every_record: a frame with at least one record of every kind.
@(private = "file")
_every_record :: proc() -> ss.Frame {
	rows := new_clone([2]ss.Row{
		{line = 5, gen = 9, flags = {.Wrap}, runs = new_clone([2]ss.Run{{style = 1, cells = 3, text = "abc"}, {style = 2, link = 4, cells = 2, text = "漢"}}, context.temp_allocator)[:]},
		{line = 6, gen = 1, flags = {.Prompt}},
	}, context.temp_allocator)
	img_frames := new_clone([2]ss.Image_Frame{{width = 1, height = 1, channels = 4, hash = 7, size = 4}, {delay_ms = 50, x = 1, y = 2, width = 1, height = 1, composition = 1, channels = 4, hash = 9, size = 4}}, context.temp_allocator)
	return {
		seq = 7, base_seq = 6, epoch = 3,
		views = new_clone([1]ss.Grid_View{{grid = 0, top_line = 5, history_count = 5, rows = 24, cols = 80, changed = rows[:]}}, context.temp_allocator)[:],
		styles = new_clone([2]ss.Style_Define{{id = 1}, {id = 2, style = {fg = {kind = .Rgb, rgb = {1, 2, 3}}, underline = .Curly, flags = {.Bold}}}}, context.temp_allocator)[:],
		links = new_clone([1]ss.Link_Define{{id = 4, uri = "https://example.com"}}, context.temp_allocator)[:],
		cursor = {row = 3, col = 4, shape = .Beam, visible = true},
		hints = ss.Ui_Hints{mouse_captured = true, pointer = "text", default_fg = {9, 9, 9}, input_modes = {key = {app_cursor = true, kitty_flags = 3, modify_other_keys = 2, keypad_app = true}, bracketed_paste = true},
			colors_set = {.Foreground, .Cursor}, cursor_color = {4, 5, 6}, reverse_video = true, palette = _two_entries(), progress = {state = 2, value = 30}},
		grids = new_clone([1]ss.Grid_Change{{op = .Create, desc = {id = 7, kind = .Popup, rect = {1, 2, 10, 3}, visible = true, title = "x", image = 42, fit = 1}}}, context.temp_allocator)[:],
		images = new_clone([1]ss.Image_Define{{id = 1, width = 1, height = 1, hash = 42, anim = 3, loops = 2, current = 1, frames = img_frames[:]}}, context.temp_allocator)[:],
		places = new_clone([1]ss.Placement{{id = 5, image = 1, line = 5, col = 2, cols = 2, rows = 1, cell_x_offset = 3, cell_y_offset = 4}}, context.temp_allocator)[:],
		unplaces = new_clone([1]u32{3}, context.temp_allocator)[:],
		undefines = new_clone([1]u32{8}, context.temp_allocator)[:],
		events = new_clone([5]ss.Event{ss.Title_Event{text = "t"}, ss.Notify_Event{title = "T", body = "B"}, ss.Clipboard_Event{target = 'c', data = {1}}, ss.Bell_Event{}, ss.Dropped_Event{count = 968}}, context.temp_allocator)[:],
	}
}

// _two_entries: OSC 4 set entries 3 and 255.
@(private = "file")
_two_entries :: proc() -> (p: ss.Palette) {
	p.rgb[3], p.rgb[255] = {1, 2, 3}, {0xfe, 0xdc, 0xba}
	p.set = {0b1000, 0, 0, 1 << 63}
	return
}

@(private = "file")
_encoded :: proc(f: ^ss.Frame) -> []u8 {
	out := make([dynamic]u8, context.temp_allocator)
	wire.encode_frame(f, &out)
	return out[:]
}

@(test)
test_ss23_frame_round_trip :: proc(t: ^testing.T) {
	f := _every_record()
	first := _encoded(&f)
	back: ss.Frame
	if !testing.expect(t, wire.decode_frame(first, &back, context.temp_allocator), "decodes") do return
	testing.expect_value(t, string(_encoded(&back)), string(first))
	testing.expect_value(t, back.views[0].changed[0].runs[1].text, "漢")
	h, has := back.hints.?
	testing.expect(t, has && h.input_modes.key.kitty_flags == 3 && h.input_modes.key.modify_other_keys == 2 && h.pointer == "text", "hints survive")
	testing.expect(t, h.colors_set == {.Foreground, .Cursor} && h.default_fg == {9, 9, 9} && h.cursor_color == {4, 5, 6}, "dynamic colours survive")
	testing.expect(t, h.reverse_video, "reverse video survives")
	testing.expect_value(t, h.palette, _two_entries())
	testing.expect_value(t, h.progress, ss.Progress{state = 2, value = 30})
	testing.expect_value(t, len(back.events), 5)
	d, is_dropped := back.events[4].(ss.Dropped_Event)
	testing.expect(t, is_dropped && d.count == 968, "a dropped count survives")
	testing.expect(t, len(back.undefines) == 1 && back.images[0].frames[1].composition == 1 && back.images[0].loops == 2, "images survive")
	testing.expect(t, len(back.places) == 1 && back.places[0].cell_x_offset == 3 && back.places[0].cell_y_offset == 4, "placement cell offsets survive")
	testing.expect(t, len(back.grids) == 1 && back.grids[0].desc.image == 42 && back.grids[0].desc.fit == 1, "grid desc image and fit survive")
}

// A real frame from the core (every visible row, styles, links) round-trips too.
@(test)
test_ss23_built_frame_round_trip :: proc(t: ^testing.T) {
	r := rig_open(t, 6, 30)
	defer rig_close(r)
	rig_feed(r, "\x1b[1;31mred\x1b[0m plain \x1b]8;;https://x.y\x07link\x1b]8;;\x07\r\n\xe6\xbc\xa2 wide")
	f, ok := rig_frame(t, r)
	if !ok do return
	first := _encoded(&f)
	back: ss.Frame
	if !testing.expect(t, wire.decode_frame(first, &back, context.temp_allocator), "decodes") do return
	testing.expect_value(t, string(_encoded(&back)), string(first))
}

// Unknown record kinds and tail fields are skipped; a cut message is refused.
@(test)
test_ss23_unknown_and_truncated :: proc(t: ^testing.T) {
	f := ss.Frame{seq = 1, epoch = 1}
	out := make([dynamic]u8, context.temp_allocator)
	wire.encode_frame(&f, &out)
	w := wire.Writer{&out}
	at := wire.begin_record(w, 200) // a kind from the future
	wire.put_u32(w, 0xdeadbeef)
	wire.end_record(w, at)
	back: ss.Frame
	testing.expect(t, wire.decode_frame(out[:], &back, context.temp_allocator), "an unknown record is skipped")
	testing.expect_value(t, back.seq, ss.Seq(1))
	testing.expect(t, !wire.decode_frame(out[:len(out) - 2], &back, context.temp_allocator), "a cut message is refused")
}

// _hints_frame: a frame whose HINTS record holds the fields an older core
// wrote, up to modifyOtherKeys, then `tail` (bytes a newer core adds).
@(private = "file")
_hints_frame :: proc(tail: []u8) -> []u8 {
	out := make([dynamic]u8, context.temp_allocator)
	f := ss.Frame{seq = 1, epoch = 1}
	wire.encode_frame(&f, &out)
	w := wire.Writer{&out}
	at := wire.begin_record(w, wire.REC_HINTS)
	wire.put_bool(w, false); wire.put_bool(w, false); wire.put_bool(w, false)
	wire.put_str(w, "")
	for _ in 0..<6 do wire.put_u8(w, 7) // default fg, default bg
	wire.put_u8(w, 0)                    // lines per wheel step
	wire.put_bool(w, false); wire.put_u8(w, 0); wire.put_u8(w, 0); wire.put_u8(w, 0)
	wire.put_bool(w, false); wire.put_bool(w, false)
	wire.put_u16(w, 0) // focused grid
	wire.put_u8(w, 1)  // modifyOtherKeys
	append(&out, ..tail)
	wire.end_record(w, at)
	return out[:]
}

// The dynamic colours are tail fields: a frame from a core without them sets
// none (its default fg/bg bytes are not colours), and bytes after them are
// skipped (a newer core's fields).
@(test)
test_ss23_hints_dynamic_color_tail :: proc(t: ^testing.T) {
	back: ss.Frame
	if !testing.expect(t, wire.decode_frame(_hints_frame({}), &back, context.temp_allocator), "an older core's hints decode") do return
	h, has := back.hints.?
	testing.expect(t, has && h.input_modes.key.modify_other_keys == 1 && h.colors_set == {}, "no colour is set by an older core")

	newer := []u8{0b111, 1, 2, 3, 0, 0, 0, 0, 0xaa, 0xbb} // all three set, cursor 1/2/3, normal video, numeric keypad, no palette, then a future field
	if !testing.expect(t, wire.decode_frame(_hints_frame(newer), &back, context.temp_allocator), "a newer core's hints decode") do return
	h, has = back.hints.?
	testing.expect(t, has && h.colors_set == {.Foreground, .Background, .Cursor} && h.cursor_color == {1, 2, 3} && h.default_bg == {7, 7, 7}, "colours read, the future field skipped")

	unknown_bits := []u8{0xf8 | 0b010, 0, 0, 0} // bits a later version may define
	if !testing.expect(t, wire.decode_frame(_hints_frame(unknown_bits), &back, context.temp_allocator), "unknown colour bits decode") do return
	h, _ = back.hints.?
	testing.expect(t, h.colors_set == {.Background}, "unknown colour bits are dropped")
}

// Reverse video (DECSCNM) is a tail field after the cursor colour: a core
// without it leaves it off, and a newer core's fields after it are skipped.
@(test)
test_ss23_hints_reverse_video_tail :: proc(t: ^testing.T) {
	back: ss.Frame
	if !testing.expect(t, wire.decode_frame(_hints_frame({0, 0, 0, 0}), &back, context.temp_allocator), "a core without reverse video decodes") do return
	h, _ := back.hints.?
	testing.expect(t, !h.reverse_video, "an older core leaves reverse video off")

	if !testing.expect(t, wire.decode_frame(_hints_frame({0, 0, 0, 0, 1, 0, 0, 0, 0xcc}), &back, context.temp_allocator), "a newer core's hints decode") do return
	h, _ = back.hints.?
	testing.expect(t, h.reverse_video, "reverse video read, the future field skipped")
}

// The application keypad (DECKPAM) is a tail field after reverse video.
@(test)
test_ss23_hints_keypad_app_tail :: proc(t: ^testing.T) {
	back: ss.Frame
	if !testing.expect(t, wire.decode_frame(_hints_frame({0, 0, 0, 0, 0}), &back, context.temp_allocator), "a core without it decodes") do return
	h, _ := back.hints.?
	testing.expect(t, !h.input_modes.key.keypad_app, "an older core leaves the keypad numeric")
	if !testing.expect(t, wire.decode_frame(_hints_frame({0, 0, 0, 0, 0, 1, 0, 0, 0xee}), &back, context.temp_allocator), "a newer core's hints decode") do return
	h, _ = back.hints.?
	testing.expect(t, h.input_modes.key.keypad_app, "keypad mode read, the future field skipped")
}

// OSC 9;4 progress is a tail field after the palette: a core without it
// leaves no progress, and a newer core's fields after it are skipped.
@(test)
test_ss23_hints_progress_tail :: proc(t: ^testing.T) {
	back: ss.Frame
	if !testing.expect(t, wire.decode_frame(_hints_frame({0, 0, 0, 0, 0, 0, 0, 0}), &back, context.temp_allocator), "a core without progress decodes") do return
	h, _ := back.hints.?
	testing.expect_value(t, h.progress, ss.Progress{})
	if !testing.expect(t, wire.decode_frame(_hints_frame({0, 0, 0, 0, 0, 0, 0, 0, 2, 30, 0xaa}), &back, context.temp_allocator), "a newer core's hints decode") do return
	h, _ = back.hints.?
	testing.expect_value(t, h.progress, ss.Progress{state = 2, value = 30})
}

// _style_frame: a frame with one STYLE record (id 1, bold) as a core without
// decorations wrote it, then `tail`.
@(private = "file")
_style_frame :: proc(tail: []u8) -> []u8 {
	out := make([dynamic]u8, context.temp_allocator)
	f := ss.Frame{seq = 1, epoch = 1}
	wire.encode_frame(&f, &out)
	w := wire.Writer{&out}
	at := wire.begin_record(w, wire.REC_STYLE)
	wire.put_u16(w, 1)
	for _ in 0 ..< 15 do wire.put_u8(w, 0) // fg, bg, underline colour: default
	wire.put_u8(w, 0)                      // underline: none
	wire.put_u8(w, 1)                      // flags: bold
	append(&out, ..tail)
	wire.end_record(w, at)
	return out[:]
}

// The overline is the STYLE record's tail field: a core without it leaves it
// off, and bits and fields after it are skipped.
@(test)
test_ss23_style_overline_tail :: proc(t: ^testing.T) {
	back: ss.Frame
	if !testing.expect(t, wire.decode_frame(_style_frame({}), &back, context.temp_allocator), "an older core's style decodes") do return
	testing.expect(t, len(back.styles) == 1 && back.styles[0].style.flags == {.Bold} && !back.styles[0].style.overline, "no overline from an older core")
	if !testing.expect(t, wire.decode_frame(_style_frame({0b11, 0xdd}), &back, context.temp_allocator), "a newer core's style decodes") do return
	testing.expect(t, len(back.styles) == 1 && back.styles[0].style.overline, "overline read, unknown bits and the future field skipped")

	f := ss.Frame{seq = 1, epoch = 1, styles = new_clone([1]ss.Style_Define{{id = 3, style = {overline = true}}}, context.temp_allocator)[:]}
	if !testing.expect(t, wire.decode_frame(_encoded(&f), &back, context.temp_allocator), "decodes") do return
	testing.expect(t, back.styles[0].style.overline, "overline survives the round trip")
}

// _grid_frame: a frame with one GRID record as a core without flags wrote it, then `tail`.
@(private = "file")
_grid_frame :: proc(tail: []u8) -> []u8 {
	out := make([dynamic]u8, context.temp_allocator)
	f := ss.Frame{seq = 1, epoch = 1}
	wire.encode_frame(&f, &out)
	w := wire.Writer{&out}
	at := wire.begin_record(w, wire.REC_GRID)
	wire.put_u8(w, 0)                                              // create
	wire.put_u16(w, 7); wire.put_u8(w, 1); wire.put_u16(w, 0)      // id, popup, parent
	wire.put_u8(w, 0); wire.put_u8(w, 0); wire.put_i32(w, 5); wire.put_u8(w, 0)
	for v in ([4]i32{1, 2, 10, 3}) do wire.put_i32(w, v)
	wire.put_u8(w, 1); wire.put_bool(w, true); wire.put_str(w, "x")
	wire.put_u32(w, 42); wire.put_u8(w, 1)                         // image, fit
	append(&out, ..tail)
	wire.end_record(w, at)
	return out[:]
}

// What the user may do with a surface is the GRID record's tail field: a core
// without it allows all, and a newer core's fields after it are skipped.
@(test)
test_ss23_grid_flags_tail :: proc(t: ^testing.T) {
	back: ss.Frame
	if !testing.expect(t, wire.decode_frame(_grid_frame({}), &back, context.temp_allocator), "an older core's grid decodes") do return
	testing.expect(t, len(back.grids) == 1 && back.grids[0].desc.fit == 1, "with its other fields")
	testing.expect_value(t, back.grids[0].desc.flags, ss.GRID_FLAGS_DEFAULT)
	if !testing.expect(t, wire.decode_frame(_grid_frame({0b01, 0xdd}), &back, context.temp_allocator), "a newer core's grid decodes") do return
	testing.expect_value(t, back.grids[0].desc.flags, ss.Grid_Flags{.Resizable})

	for flags in ([?]ss.Grid_Flags{{}, {.Resizable}, {.Accept_Input}, {.Resizable, .Accept_Input}}) {
		f := ss.Frame{seq = 1, epoch = 1, grids = new_clone([1]ss.Grid_Change{{op = .Create, desc = {id = 7, kind = .Popup, flags = flags}}}, context.temp_allocator)[:]}
		if !testing.expect(t, wire.decode_frame(_encoded(&f), &back, context.temp_allocator), "decodes") do return
		testing.expect_value(t, back.grids[0].desc.flags, flags)
	}
}

// The palette a program set (OSC 4) is a tail field after the keypad mode: a
// core without it sets no entry, a listed entry is set, the rest stay the
// client's, and a newer core's fields after it are skipped.
@(test)
test_ss23_hints_palette_tail :: proc(t: ^testing.T) {
	back: ss.Frame
	if !testing.expect(t, wire.decode_frame(_hints_frame({0, 0, 0, 0, 0, 0}), &back, context.temp_allocator), "a core without the palette decodes") do return
	h, _ := back.hints.?
	testing.expect_value(t, h.palette.set, [4]u64{})

	two := []u8{0, 0, 0, 0, 0, 0, 2, 0, 1, 0x12, 0x34, 0x56, 200, 7, 8, 9, 0xcc}
	if !testing.expect(t, wire.decode_frame(_hints_frame(two), &back, context.temp_allocator), "a newer core's palette decodes") do return
	h, _ = back.hints.?
	testing.expect_value(t, h.palette.set, [4]u64{0b10, 0, 0, 1 << (200 - 192)})
	testing.expect(t, h.palette.rgb[1] == {0x12, 0x34, 0x56} && h.palette.rgb[200] == {7, 8, 9}, "entries read, the future field skipped")

	short := []u8{0, 0, 0, 0, 0, 0, 2, 0, 1, 0x12, 0x34, 0x56}
	testing.expect(t, !wire.decode_frame(_hints_frame(short), &back, context.temp_allocator), "a palette cut short is refused")
}

@(test)
test_ss23_input_round_trip :: proc(t: ^testing.T) {
	inputs := [?]ss.Input{
		ie.Key_Event{key = .Char, char = 'a', mods = {.Ctrl}, kind = .Press},
		ie.Mouse_Event{kind = .Press, button = .Right, mods = {.Shift}, col = 3, row = 4, px = 30, py = 40},
		ss.Wheel_Input{steps = -2, col = 1, row = 2, px = 3, py = 4, mods = {.Alt}},
		ss.Paste_Input{text = "hi\x1b[201~"},
		ss.Focus_Input{focused = true},
		ss.Resize_Input{cols = 80, rows = 24, xpixel = 800, ypixel = 480},
		ss.Raw_Input{bytes = {0x1b, 'x'}},
		ss.Surface_Input{op = .Resize, id = 3, cols = 40, rows = 12, width_px = 640, height_px = 360, scale_pct = 200},
	}
	for input, i in inputs {
		grid := ss.Grid_Id(i % 2 * 7) // every other one for surface 7
		out := make([dynamic]u8, context.temp_allocator)
		wire.encode_input(input, grid, &out)
		back, back_grid, ok := wire.decode_input(out[:])
		if !testing.expectf(t, ok && back_grid == grid, "%v for grid %d decodes (grid %d)", input, grid, back_grid) do return
		again := make([dynamic]u8, context.temp_allocator)
		wire.encode_input(back, back_grid, &again)
		testing.expect_value(t, string(again[:]), string(out[:]))
	}
	_, _, ok := wire.decode_input({250, 0, 0, 0, 0})
	testing.expect(t, !ok, "an unknown input kind is refused")
}

// A key's high modifier bits (hyper, meta, caps lock, num lock) are a tail
// field: the mods byte an older core reads stays within 0xF, and a key from
// an older viewer (no tail) decodes with the low bits only.
@(test)
test_key_high_mods_tail :: proc(t: ^testing.T) {
	out := make([dynamic]u8, context.temp_allocator)
	key := ie.Key_Event{key = .Char, char = 'a', mods = {.Ctrl, .Caps_Lock, .Num_Lock, .Hyper}, kind = .Press}
	wire.encode_input(key, 0, &out)
	// kind · u32 len · u8 key · u32 char · u8 mods · u8 kind · tail u8 · 3 × u32 · tail u8 key flags
	if !testing.expect_value(t, len(out), 1 + 4 + 8 + 12 + 1) do return
	testing.expect_value(t, out[10], u8(0x4)) // the old mods byte: ctrl only
	back, _, ok := wire.decode_input(out[:])
	testing.expect(t, ok && back.(ie.Key_Event).mods == key.mods, "all bits come back")

	old := []u8{1, 7, 0, 0, 0, 1, 'a', 0, 0, 0, 0x5, 1} // an older viewer's Shift+Ctrl+a
	back, _, ok = wire.decode_input(old)
	testing.expect(t, ok && back.(ie.Key_Event).mods == {.Shift, .Ctrl}, "a key without the tail decodes")
}

// Flags 4 and 16 need what the viewer's layout says: shifted key, base
// layout key and text are tail fields; a key without them reads 0 (not said).
@(test)
test_key_layout_tail :: proc(t: ^testing.T) {
	out := make([dynamic]u8, context.temp_allocator)
	key := ie.Key_Event{key = .Char, char = '7', mods = {.Shift}, kind = .Press, shifted = '/', base = '7', text = '/'}
	wire.encode_input(key, 0, &out)
	back, _, ok := wire.decode_input(out[:])
	testing.expect(t, ok && back.(ie.Key_Event) == key, "the layout's say comes back")

	short := []u8{1, 8, 0, 0, 0, 1, 'a', 0, 0, 0, 0, 1, 0} // a viewer with the mods tail only
	back, _, ok = wire.decode_input(short)
	k := back.(ie.Key_Event)
	testing.expect(t, ok && k.shifted == 0 && k.base == 0 && k.text == 0, "absent: not said")
}

// Tail field: u8 key flags (bit 0: kitty_super_keys; absent: 0).
@(test)
test_key_flags_tail :: proc(t: ^testing.T) {
	out := make([dynamic]u8, context.temp_allocator)
	key := ie.Key_Event{key = .Left, mods = {.Super}, kind = .Press, kitty_super_keys = true}
	wire.encode_input(key, 0, &out)
	testing.expect_value(t, out[len(out) - 1], wire.KEY_FLAG_KITTY_SUPER)
	back, _, ok := wire.decode_input(out[:])
	testing.expect(t, ok && back.(ie.Key_Event) == key, "key flags bit 0 round-trips")

	// Older viewer without the key flags tail (20-byte body: 7 base + 1 more mods + 12 layout): bit defaults to 0.
	old := []u8{1, 20, 0, 0, 0, u8(ie.Key.Left), 0, 0, 0, 0, 0x8, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}
	back, _, ok = wire.decode_input(old)
	testing.expect(t, ok && !back.(ie.Key_Event).kitty_super_keys, "absent key flags tail decodes as 0")
}

@(test)
test_ss23_stream_messages :: proc(t: ^testing.T) {
	stream := make([dynamic]u8, context.temp_allocator)
	for body in ([]string{"one", "", "three"}) {
		at := wire.begin_message(&stream)
		append(&stream, body)
		wire.end_message(&stream, at)
	}
	msg := make([dynamic]u8, context.temp_allocator)
	for want in ([]string{"one", "", "three"}) {
		if !testing.expect_value(t, wire.take_message(&stream, &msg), wire.Take_Result.Message) do return
		testing.expect_value(t, string(msg[:]), want)
	}
	testing.expect_value(t, wire.take_message(&stream, &msg), wire.Take_Result.Need_More)
	append(&stream, 0xff, 0xff, 0xff, 0x7f)
	testing.expect_value(t, wire.take_message(&stream, &msg), wire.Take_Result.Broken)
}

// A pixel chunk round-trips and is never taken for a frame, nor a frame for it.
@(test)
test_s6c_pixel_chunk_round_trip :: proc(t: ^testing.T) {
	out := make([dynamic]u8, context.temp_allocator)
	px := []u8{1, 2, 3, 4}
	wire.encode_pixels({hash = 9, total = 8, offset = 4, bytes = px}, &out)
	c, ok := wire.decode_pixels(out[:])
	testing.expect(t, ok && c.hash == 9 && c.total == 8 && c.offset == 4 && string(c.bytes) == string(px), "the chunk survives")
	f: ss.Frame
	testing.expect(t, !wire.decode_frame(out[:], &f, context.temp_allocator), "a chunk is no frame")
	frame := ss.Frame{seq = 1, epoch = 1}
	clear(&out)
	wire.encode_frame(&frame, &out)
	_, is_px := wire.decode_pixels(out[:])
	testing.expect(t, !is_px, "a frame is no chunk")
	clear(&out)
	wire.encode_pixels({hash = 9, total = 5, offset = 4, bytes = px}, &out)
	_, past := wire.decode_pixels(out[:])
	testing.expect(t, !past, "a chunk past its total is refused")
}

// M6: Clear_History_Input round-trips cleanly over the viewer input wire format.
@(test)
test_m6_clear_history_input_round_trip :: proc(t: ^testing.T) {
	out := make([dynamic]u8, context.temp_allocator)
	wire.encode_input(ss.Clear_History_Input{}, 3, &out)
	got, grid, ok := wire.decode_input(out[:])
	testing.expect(t, ok, "Clear_History_Input decodes")
	testing.expect_value(t, grid, ss.Grid_Id(3))
	_, is_clear := got.(ss.Clear_History_Input)
	testing.expect(t, is_clear, "decoded variant is Clear_History_Input")
}
