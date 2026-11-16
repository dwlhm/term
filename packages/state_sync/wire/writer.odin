package state_sync_wire

// The binary encoding of the State Sync model (spec 2, "Encoding"): little
// endian, strings and byte runs prefixed with their u32 length. A message is
// a sequence of records [u8 kind][u32 length][body]; a decoder skips kinds it
// does not know and fields past the ones it knows (D12), so later versions
// only add kinds and tail fields. Decoding reuses platform/ipc's Wire_Reader;
// the writer grows its buffer because a frame's size is not known up front.

import ipc "../../../src/platform/ipc"

Writer :: struct {
	buf: ^[dynamic]u8,
}

put_u8  :: proc(w: Writer, v: u8)  { append(w.buf, v) }
put_u16 :: proc(w: Writer, v: u16) { append(w.buf, u8(v), u8(v >> 8)) }
put_u32 :: proc(w: Writer, v: u32) { append(w.buf, u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24)) }
put_u64 :: proc(w: Writer, v: u64) { put_u32(w, u32(v)); put_u32(w, u32(v >> 32)) }
put_i16 :: proc(w: Writer, v: i16) { put_u16(w, u16(v)) }
put_i32 :: proc(w: Writer, v: i32) { put_u32(w, u32(v)) }
put_i64 :: proc(w: Writer, v: i64) { put_u64(w, u64(v)) }
put_bool :: proc(w: Writer, v: bool) { put_u8(w, 1 if v else 0) }

put_bytes :: proc(w: Writer, b: []u8) {
	put_u32(w, u32(len(b)))
	append(w.buf, ..b)
}

put_str :: proc(w: Writer, s: string) { put_bytes(w, transmute([]u8)s) }

// begin_record writes a record header and returns where its length goes;
// end_record fills it in.
begin_record :: proc(w: Writer, kind: u8) -> int {
	put_u8(w, kind)
	at := len(w.buf)
	put_u32(w, 0)
	return at
}

end_record :: proc(w: Writer, at: int) {
	n := u32(len(w.buf) - at - 4)
	w.buf[at], w.buf[at + 1], w.buf[at + 2], w.buf[at + 3] = u8(n), u8(n >> 8), u8(n >> 16), u8(n >> 24)
}

// Record: one record of a message; body is a view into the message.
Record :: struct {
	kind: u8,
	body: []u8,
}

// next_record takes the next record off r; ok = false at the end or when the
// message is cut short (then r.ok is false too).
next_record :: proc(r: ^ipc.Wire_Reader) -> (rec: Record, ok: bool) {
	if r.off >= len(r.buf) do return {}, false
	rec.kind = ipc.wr_u8(r)
	n := int(ipc.wr_u32(r))
	if !r.ok || n > len(r.buf) - r.off {
		r.ok = false
		return {}, false
	}
	rec.body = r.buf[r.off:][:n]
	r.off += n
	return rec, true
}

// On a byte stream (an attach channel's DATA) each message is prefixed with
// its u32 length, so the reader can cut the stream back into messages.
MAX_MESSAGE :: 64 << 20 // a longer prefix means a broken stream

begin_message :: proc(out: ^[dynamic]u8) -> int {
	at := len(out)
	put_u32(Writer{out}, 0)
	return at
}

end_message :: proc(out: ^[dynamic]u8, at: int) {
	n := u32(len(out) - at - 4)
	out[at], out[at + 1], out[at + 2], out[at + 3] = u8(n), u8(n >> 8), u8(n >> 16), u8(n >> 24)
}

Take_Result :: enum u8 { Need_More, Message, Broken }

// take_message moves the first whole message of stream into msg (replacing
// msg's contents) and drops it from stream.
take_message :: proc(stream: ^[dynamic]u8, msg: ^[dynamic]u8) -> Take_Result {
	if len(stream) < 4 do return .Need_More
	n := int(stream[0]) | int(stream[1]) << 8 | int(stream[2]) << 16 | int(stream[3]) << 24
	if n > MAX_MESSAGE do return .Broken
	if len(stream) < 4 + n do return .Need_More
	clear(msg)
	append(msg, ..stream[4:][:n])
	remove_range(stream, 0, 4 + n)
	return .Message
}
