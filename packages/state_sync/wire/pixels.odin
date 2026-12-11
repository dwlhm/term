package state_sync_wire

// Image pixels as messages on the attach stream (D10), for a client that
// takes no fds: a message whose first record is REC_PIXELS carries one
// chunk, never a frame. Chunks of a hash come in order, offset 0 first.

import codec "../../ipc/codec"

REC_PIXELS :: u8(13)

PIXEL_CHUNK :: 64 << 10 // pixel bytes one message carries at most

Pixel_Chunk :: struct {
	hash:   u64,
	total:  u32, // bytes of the whole frame's pixels
	offset: u32,
	bytes:  []u8, // a view into the message
}

encode_pixels :: proc(c: Pixel_Chunk, out: ^[dynamic]u8) {
	w := Writer{out}
	at := begin_record(w, REC_PIXELS)
	put_u64(w, c.hash); put_u32(w, c.total); put_u32(w, c.offset); put_bytes(w, c.bytes)
	end_record(w, at)
}

// decode_pixels reads a pixel message; ok = false for any other message
// (a frame) or a chunk that does not fit its total.
decode_pixels :: proc(msg: []u8) -> (c: Pixel_Chunk, ok: bool) {
	r := codec.wire_reader(msg)
	rec := next_record(&r) or_return
	if rec.kind != REC_PIXELS do return
	b := codec.wire_reader(rec.body)
	c.hash, c.total, c.offset, c.bytes = codec.wr_u64(&b), codec.wr_u32(&b), codec.wr_u32(&b), codec.wr_bytes(&b)
	if !b.ok || u64(c.offset) + u64(len(c.bytes)) > u64(c.total) || len(c.bytes) == 0 do return
	return c, true
}
