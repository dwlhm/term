package state_sync_wire

// Semantic input (D7) and acknowledgements ↔ bytes. One input is one record,
// after an IN_GRID record when it is meant for an OSC 8400 surface (D9).

import ss ".."
import ie "../../vt/input_encode"
import codec "../../ipc/codec"

IN_KEY    :: u8(1)
IN_MOUSE  :: u8(2)
IN_WHEEL  :: u8(3)
IN_PASTE  :: u8(4)
IN_FOCUS  :: u8(5)
IN_RESIZE :: u8(6)
IN_RAW    :: u8(7)
IN_SURFACE       :: u8(8)
IN_GRID          :: u8(9) // u16 grid the next input is for; absent = grid 0
IN_CLEAR_HISTORY :: u8(10)

KEY_FLAG_KITTY_SUPER :: u8(1) // bit 0: Cmd/Super line-editing keys are sent in the kitty protocol form

encode_input :: proc(input: ss.Input, grid: ss.Grid_Id, out: ^[dynamic]u8) {
	w := Writer{out}
	if grid != 0 {
		at := begin_record(w, IN_GRID); put_u16(w, u16(grid)); end_record(w, at)
	}
	switch e in input {
	case ie.Key_Event:
		at := begin_record(w, IN_KEY)
		mods := transmute(u8)e.mods
		put_u8(w, u8(e.key)); put_u32(w, u32(e.char)); put_u8(w, mods & 0xF); put_u8(w, u8(e.kind))
		put_u8(w, mods >> 4) // tail field: hyper, meta, caps lock, num lock (a core before them refuses mods > 0xF)
		put_u32(w, u32(e.shifted)); put_u32(w, u32(e.base)); put_u32(w, u32(e.text)) // tail fields: the layout's say
		put_u8(w, KEY_FLAG_KITTY_SUPER if e.kitty_super_keys else 0) // tail field: key flags (bit 0: kitty_super_keys)
		end_record(w, at)
	case ie.Mouse_Event:
		at := begin_record(w, IN_MOUSE)
		put_u8(w, u8(e.kind)); put_u8(w, u8(e.button)); put_u8(w, transmute(u8)e.mods)
		put_u32(w, u32(e.col)); put_u32(w, u32(e.row)); put_u32(w, u32(e.px)); put_u32(w, u32(e.py))
		end_record(w, at)
	case ss.Wheel_Input:
		at := begin_record(w, IN_WHEEL)
		put_i16(w, e.steps); put_u8(w, transmute(u8)e.mods)
		put_u32(w, u32(e.col)); put_u32(w, u32(e.row)); put_u32(w, u32(e.px)); put_u32(w, u32(e.py))
		end_record(w, at)
	case ss.Paste_Input:
		at := begin_record(w, IN_PASTE); put_str(w, e.text); end_record(w, at)
	case ss.Focus_Input:
		at := begin_record(w, IN_FOCUS); put_bool(w, e.focused); end_record(w, at)
	case ss.Resize_Input:
		at := begin_record(w, IN_RESIZE)
		put_u16(w, e.cols); put_u16(w, e.rows); put_u16(w, e.xpixel); put_u16(w, e.ypixel)
		end_record(w, at)
	case ss.Raw_Input:
		at := begin_record(w, IN_RAW); put_bytes(w, e.bytes); end_record(w, at)
	case ss.Surface_Input:
		at := begin_record(w, IN_SURFACE)
		put_u8(w, u8(e.op)); put_u16(w, u16(e.id)); put_u16(w, e.cols); put_u16(w, e.rows)
		put_u32(w, e.width_px); put_u32(w, e.height_px); put_u16(w, e.scale_pct)
		end_record(w, at)
	case ss.Clear_History_Input:
		at := begin_record(w, IN_CLEAR_HISTORY)
		end_record(w, at)
	}
}

// decode_surface_input reads a Surface_Input body; ok = false for an unknown op.
decode_surface_input :: proc(b: ^codec.Wire_Reader) -> (in_: ss.Surface_Input, ok: bool) {
	op := codec.wr_u8(b)
	if op > u8(max(ss.Surface_Op)) do return {}, false
	return ss.Surface_Input{
		op = ss.Surface_Op(op),
		id = ss.Grid_Id(codec.wr_u16(b)),
		cols = codec.wr_u16(b),
		rows = codec.wr_u16(b),
		width_px = codec.wr_u32(b),
		height_px = codec.wr_u32(b),
		scale_pct = codec.wr_u16(b),
	}, true
}

// decode_input reads one input record; ok = false for a malformed or unknown
// one (a client of a newer version may send kinds this core does not know).
decode_input :: proc(msg: []u8) -> (input: ss.Input, grid: ss.Grid_Id, ok: bool) {
	r := codec.wire_reader(msg)
	rec := next_record(&r) or_return
	if rec.kind == IN_GRID {
		g := codec.wire_reader(rec.body)
		grid = ss.Grid_Id(codec.wr_u16(&g))
		if !g.ok || grid == 0 do return
		rec = next_record(&r) or_return
	}
	b := codec.wire_reader(rec.body)
	switch rec.kind {
	case IN_KEY:
		k, ch, mods, kind := codec.wr_u8(&b), codec.wr_u32(&b), codec.wr_u8(&b), codec.wr_u8(&b)
		if k > u8(max(ie.Key)) || kind < 1 || kind > 3 || mods > 0xF do return nil, 0, false
		if b.off < len(b.buf) do mods |= (codec.wr_u8(&b) & 0xF) << 4 // tail field: the high modifier bits
		ev := ie.Key_Event{key = ie.Key(k), char = rune(ch), mods = transmute(ie.Mods)mods, kind = ie.Key_Event_Kind(kind)}
		if b.off < len(b.buf) { // tail fields: shifted key, base layout key, text (0 = not said)
			ev.shifted, ev.base, ev.text = _rune(codec.wr_u32(&b)), _rune(codec.wr_u32(&b)), _rune(codec.wr_u32(&b))
		}
		if b.off < len(b.buf) { // tail field: key flags (bit 0: kitty_super_keys; absent: 0)
			ev.kitty_super_keys = (codec.wr_u8(&b) & KEY_FLAG_KITTY_SUPER) != 0
		}
		input = ev
	case IN_MOUSE:
		kind, button, mods := codec.wr_u8(&b), codec.wr_u8(&b), codec.wr_u8(&b)
		if kind > u8(max(ie.Mouse_Kind)) || button > u8(max(ie.Mouse_Button)) || mods > 0xF do return nil, 0, false
		ev := ie.Mouse_Event{kind = ie.Mouse_Kind(kind), button = ie.Mouse_Button(button), mods = transmute(ie.Mods)mods}
		ev.col, ev.row, ev.px, ev.py = int(codec.wr_u32(&b)), int(codec.wr_u32(&b)), int(codec.wr_u32(&b)), int(codec.wr_u32(&b))
		input = ev
	case IN_WHEEL:
		wh := ss.Wheel_Input{steps = i16(codec.wr_u16(&b)), mods = transmute(ie.Mods)(codec.wr_u8(&b) & 0xF)}
		wh.col, wh.row, wh.px, wh.py = int(codec.wr_u32(&b)), int(codec.wr_u32(&b)), int(codec.wr_u32(&b)), int(codec.wr_u32(&b))
		input = wh
	case IN_PASTE:  input = ss.Paste_Input{text = codec.wr_str(&b)}
	case IN_FOCUS:  input = ss.Focus_Input{focused = codec.wr_bool(&b)}
	case IN_RESIZE: input = ss.Resize_Input{cols = codec.wr_u16(&b), rows = codec.wr_u16(&b), xpixel = codec.wr_u16(&b), ypixel = codec.wr_u16(&b)}
	case IN_RAW:    input = ss.Raw_Input{bytes = codec.wr_bytes(&b)}
	case IN_SURFACE:
		surface := decode_surface_input(&b) or_return
		input = surface
	case IN_CLEAR_HISTORY:
		input = ss.Clear_History_Input{}
	case:           return nil, 0, false
	}
	return input, grid, b.ok
}

// _rune: a code point off the wire; 0 (not said) for anything else.
@(private = "file")
_rune :: proc(v: u32) -> rune {
	return rune(v) if v <= 0x10FFFF && (v < 0xD800 || v > 0xDFFF) else 0
}

// Acks are a bare u64 seq.
encode_ack :: proc(seq: ss.Seq, out: ^[dynamic]u8) { put_u64(Writer{out}, seq) }

decode_ack :: proc(msg: []u8) -> (ss.Seq, bool) {
	r := codec.wire_reader(msg)
	seq := codec.wr_u64(&r)
	return seq, codec.wr_done(&r)
}
