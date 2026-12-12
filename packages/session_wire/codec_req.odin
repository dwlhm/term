package session_wire

// Encoders/decoders for the request bodies of msg_req.odin. Each dec_* has
// the shape ipc.request_decode takes: it reads the whole body, and leaves
// structural failures in r.ok (request_decode then answers Bad_Request).

import "core:strings"
import codec "../ipc/codec"

dec_empty :: proc(r: ^codec.Wire_Reader) -> Empty_Request { return {} }

// dec_id reads a bare u32 session id (KILL).
dec_id :: proc(r: ^codec.Wire_Reader) -> u32 { return codec.wr_u32(r) }

dec_create :: proc(r: ^codec.Wire_Reader) -> (m: Create_Request) {
	start := r.off
	dec_spawn(r, &m.spec)
	m.raw = r.buf[start:r.off]
	if r.ok && r.off < len(r.buf) do m.caps = codec.wr_u64(r)
	if r.ok && r.off < len(r.buf) do m.budget_min, m.budget_max = codec.wr_u64(r), codec.wr_u64(r)
	if r.ok && r.off < len(r.buf) do m.model = codec.wr_u32(r)
	if r.ok && r.off < len(r.buf) {
		@(thread_local) scratch: Contract_Scratch
		m.confine = true
		m.contract = dec_contract(r, &scratch)
		m.principal = codec.wr_str(r)
	}
	return
}

// enc_create_tail writes what follows the Spawn_Msg of a CREATE that attaches
// its creator (caps, history budget, model version) or confines the session
// (all of them, then contract and principal); caps 0 attaches nobody. Like
// dec_narrow, a decoded contract lives in its thread's scratch until the
// receiver keeps it.
enc_create_tail :: proc(w: ^codec.Wire_Writer, m: Create_Request) {
	codec.ww_u64(w, m.caps)
	codec.ww_u64(w, m.budget_min)
	codec.ww_u64(w, m.budget_max)
	codec.ww_u32(w, m.model)
	if !m.confine do return
	enc_contract(w, m.contract)
	codec.ww_str(w, m.principal)
}

enc_observe_req :: proc(w: ^codec.Wire_Writer, m: Observe_Request) { codec.ww_u32(w, m.id); codec.ww_u32(w, m.lines) }
dec_observe_req :: proc(r: ^codec.Wire_Reader) -> Observe_Request { return {codec.wr_u32(r), codec.wr_u32(r)} }

enc_read_req :: proc(w: ^codec.Wire_Writer, m: Read_Request) {
	codec.ww_u32(w, m.id)
	codec.ww_u32(w, m.history)
	codec.ww_bool(w, m.last)
}
dec_read_req :: proc(r: ^codec.Wire_Reader) -> (m: Read_Request) {
	m.id = codec.wr_u32(r)
	m.history = codec.wr_u32(r)
	if !codec.wr_done(r) do m.last = codec.wr_bool(r)
	return
}

// The bytes are the rest of the body, without a length.
enc_send_req :: proc(w: ^codec.Wire_Writer, m: Send_Request) {
	codec.ww_u32(w, m.id)
	if !w.ok || w.n + len(m.bytes) > len(w.buf) {
		w.ok = false
		return
	}
	w.n += copy(w.buf[w.n:], m.bytes)
}

dec_send_req :: proc(r: ^codec.Wire_Reader) -> (m: Send_Request) {
	m.id = codec.wr_u32(r)
	if r.ok do m.bytes, r.off = r.buf[r.off:], len(r.buf)
	return
}

enc_signal_req :: proc(w: ^codec.Wire_Writer, m: Signal_Request) { codec.ww_u32(w, m.id); codec.ww_i32(w, m.signal) }
dec_signal_req :: proc(r: ^codec.Wire_Reader) -> Signal_Request { return {codec.wr_u32(r), codec.wr_i32(r)} }

enc_size_req :: proc(w: ^codec.Wire_Writer, m: Size_Request) { codec.ww_u32(w, m.id); enc_size(w, m.size) }
dec_size_req :: proc(r: ^codec.Wire_Reader) -> Size_Request { return {codec.wr_u32(r), dec_size(r)} }

enc_lease_req :: proc(w: ^codec.Wire_Writer, m: Lease_Request) { codec.ww_u32(w, m.id); codec.ww_str(w, m.owner) }
dec_lease_req :: proc(r: ^codec.Wire_Reader) -> Lease_Request { return {codec.wr_u32(r), codec.wr_str(r)} }

enc_lease_flag :: proc(w: ^codec.Wire_Writer, m: Lease_Flag_Request) { codec.ww_u32(w, m.id); codec.ww_bool(w, m.on) }
dec_lease_flag :: proc(r: ^codec.Wire_Reader) -> Lease_Flag_Request { return {codec.wr_u32(r), codec.wr_bool(r)} }

// dec_act reads MSG_ACT (encoded by enc_act_keys/_text/_mouse); the core
// checks the keys, text and mouse event against the session's modes.
dec_act :: proc(r: ^codec.Wire_Reader) -> (m: Act_Request) {
	m.id = codec.wr_u32(r)
	kind := codec.wr_u8(r)
	if kind < u8(Act_Kind.Keys) || kind > u8(Act_Kind.Batch) {
		r.ok = false
		return
	}
	m.kind = Act_Kind(kind)
	switch m.kind {
	case .Keys:
		n := codec.wr_u32(r)
		if n == 0 || n > ACT_KEYS_MAX {
			r.ok = false
			return
		}
		m.n_keys = int(n)
		for i in 0 ..< m.n_keys do m.keys[i] = dec_act_key(r)
	case .Text:
		m.paste = codec.wr_bool(r)
		m.text = codec.wr_str(r)
	case .Mouse:
		m.mouse = dec_act_mouse(r)
	case .Batch:
		n := codec.wr_u32(r)
		if n == 0 || n > ACT_ITEMS_MAX {
			r.ok = false
			return
		}
		m.n_items = int(n)
		for i in 0 ..< m.n_items {
			m.items[i] = dec_act_batch_item(r)
		}
	}
	return
}

enc_narrow :: proc(w: ^codec.Wire_Writer, m: Narrow_Request) {
	enc_contract(w, m.contract)
	codec.ww_str(w, m.principal)
	codec.ww_bool(w, m.remote)
}

// dec_narrow: the contract's guests and targets are read into this thread's
// scratch (a decode on another thread leaves them be); a receiver keeps them
// with contract_keep before it reads the next. A body without the 0.11.0
// tails names no principal and stays Local.
dec_narrow :: proc(r: ^codec.Wire_Reader) -> (m: Narrow_Request) {
	@(thread_local) scratch: Contract_Scratch
	m.contract = dec_contract(r, &scratch)
	if !codec.wr_done(r) do m.principal = codec.wr_str(r)
	if !codec.wr_done(r) do m.remote = codec.wr_bool(r)
	return
}

enc_guest_start :: proc(w: ^codec.Wire_Writer, m: Guest_Start_Request) {
	codec.ww_u32(w, m.pid); codec.ww_i64(w, m.start_ns); codec.ww_str(w, m.name)
	enc_contract(w, m.contract)
	codec.ww_u8(w, m.auth)
}

// dec_guest_start: like dec_narrow, the contract lives in its thread's
// scratch until the receiver keeps it.
dec_guest_start :: proc(r: ^codec.Wire_Reader) -> (m: Guest_Start_Request) {
	@(thread_local) scratch: Contract_Scratch
	m.pid, m.start_ns, m.name = codec.wr_u32(r), codec.wr_i64(r), codec.wr_str(r)
	m.contract = dec_contract(r, &scratch)
	if !codec.wr_done(r) do m.auth = codec.wr_u8(r)
	return
}

enc_client_row :: proc(w: ^codec.Wire_Writer, m: Client_Row) {
	codec.ww_u32(w, m.id); codec.ww_u8(w, u8(m.role)); codec.ww_bool(w, m.control); codec.ww_bool(w, m.local)
	codec.ww_str(w, m.principal); codec.ww_u32(w, m.idle_s)
	n := min(len(m.attaches), CLIENT_MAX_ATTACHES)
	codec.ww_u32(w, u32(n))
	for a in m.attaches[:n] {
		codec.ww_u32(w, a.session); codec.ww_bool(w, a.observe); codec.ww_bool(w, a.frames)
	}
	codec.ww_bool(w, m.remote)
}

// CLIENT_ATTACH_BYTES: a Client_Attach on the wire, u32 session · bool observe · bool frames.
CLIENT_ATTACH_BYTES :: 4 + 1 + 1

// dec_client_row: the principal and the attaches go to allocator, so a row
// outlives the reader's buffer (an ipc Answer body ends with the client's
// next call; termd grant ls prints the rows after closing).
dec_client_row :: proc(r: ^codec.Wire_Reader, allocator := context.temp_allocator) -> (m: Client_Row) {
	m.id, m.role, m.control, m.local = codec.wr_u32(r), Stream_Role(codec.wr_u8(r)), codec.wr_bool(r), codec.wr_bool(r)
	principal := codec.wr_str(r) // a view: copied once the row checks out
	m.idle_s = codec.wr_u32(r)
	n := dec_count(r, CLIENT_ATTACH_BYTES)
	if !r.ok || n > CLIENT_MAX_ATTACHES {
		r.ok = false
		return
	}
	m.principal = strings.clone(principal, allocator)
	m.attaches = make([]Client_Attach, n, allocator)
	for &a in m.attaches do a = {session = codec.wr_u32(r), observe = codec.wr_bool(r), frames = codec.wr_bool(r)}
	m.remote = codec.wr_bool(r)
	return
}

enc_client_detach :: proc(w: ^codec.Wire_Writer, m: Client_Detach_Request) { codec.ww_u32(w, m.client); codec.ww_u32(w, m.session) }
dec_client_detach :: proc(r: ^codec.Wire_Reader) -> Client_Detach_Request { return {codec.wr_u32(r), codec.wr_u32(r)} }
