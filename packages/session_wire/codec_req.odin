package session_wire

// Encoders/decoders for the request bodies of msg_req.odin. Each dec_* has
// the shape ipc.request_decode takes: it reads the whole body, and leaves
// structural failures in r.ok (request_decode then answers Bad_Request).

import ipc "../ipc"

dec_empty :: proc(r: ^ipc.Wire_Reader) -> Empty_Request { return {} }

// dec_id reads a bare u32 session id (KILL).
dec_id :: proc(r: ^ipc.Wire_Reader) -> u32 { return ipc.wr_u32(r) }

dec_create :: proc(r: ^ipc.Wire_Reader) -> (m: Create_Request) {
	start := r.off
	dec_spawn(r, &m.spec)
	m.raw = r.buf[start:r.off]
	if r.ok && r.off < len(r.buf) do m.caps = ipc.wr_u64(r)
	if r.ok && r.off < len(r.buf) do m.budget_min, m.budget_max = ipc.wr_u64(r), ipc.wr_u64(r)
	if r.ok && r.off < len(r.buf) do m.model = ipc.wr_u32(r)
	if r.ok && r.off < len(r.buf) do m.notify = ipc.wr_u32(r)
	return
}

// enc_create_tail writes what follows the Spawn_Msg of a CREATE that attaches
// its creator (caps, history budget, model version).
enc_create_tail :: proc(w: ^ipc.Wire_Writer, m: Create_Request) {
	ipc.ww_u64(w, m.caps)
	ipc.ww_u64(w, m.budget_min)
	ipc.ww_u64(w, m.budget_max)
	ipc.ww_u32(w, m.model)
	ipc.ww_u32(w, m.notify)
}

enc_observe_req :: proc(w: ^ipc.Wire_Writer, m: Observe_Request) { ipc.ww_u32(w, m.id); ipc.ww_u32(w, m.lines) }
dec_observe_req :: proc(r: ^ipc.Wire_Reader) -> Observe_Request { return {ipc.wr_u32(r), ipc.wr_u32(r)} }

enc_read_req :: proc(w: ^ipc.Wire_Writer, m: Read_Request) {
	ipc.ww_u32(w, m.id)
	ipc.ww_u32(w, m.history)
	ipc.ww_bool(w, m.last)
}
dec_read_req :: proc(r: ^ipc.Wire_Reader) -> (m: Read_Request) {
	m.id = ipc.wr_u32(r)
	m.history = ipc.wr_u32(r)
	if !ipc.wr_done(r) do m.last = ipc.wr_bool(r)
	return
}

// The bytes are the rest of the body, without a length.
enc_send_req :: proc(w: ^ipc.Wire_Writer, m: Send_Request) {
	ipc.ww_u32(w, m.id)
	if !w.ok || w.n + len(m.bytes) > len(w.buf) {
		w.ok = false
		return
	}
	w.n += copy(w.buf[w.n:], m.bytes)
}

dec_send_req :: proc(r: ^ipc.Wire_Reader) -> (m: Send_Request) {
	m.id = ipc.wr_u32(r)
	if r.ok do m.bytes, r.off = r.buf[r.off:], len(r.buf)
	return
}

enc_signal_req :: proc(w: ^ipc.Wire_Writer, m: Signal_Request) { ipc.ww_u32(w, m.id); ipc.ww_i32(w, m.signal) }
dec_signal_req :: proc(r: ^ipc.Wire_Reader) -> Signal_Request { return {ipc.wr_u32(r), ipc.wr_i32(r)} }

enc_size_req :: proc(w: ^ipc.Wire_Writer, m: Size_Request) { ipc.ww_u32(w, m.id); enc_size(w, m.size) }
dec_size_req :: proc(r: ^ipc.Wire_Reader) -> Size_Request { return {ipc.wr_u32(r), dec_size(r)} }

enc_lease_req :: proc(w: ^ipc.Wire_Writer, m: Lease_Request) { ipc.ww_u32(w, m.id); ipc.ww_str(w, m.owner) }
dec_lease_req :: proc(r: ^ipc.Wire_Reader) -> Lease_Request { return {ipc.wr_u32(r), ipc.wr_str(r)} }

enc_lease_flag :: proc(w: ^ipc.Wire_Writer, m: Lease_Flag_Request) { ipc.ww_u32(w, m.id); ipc.ww_bool(w, m.on) }
dec_lease_flag :: proc(r: ^ipc.Wire_Reader) -> Lease_Flag_Request { return {ipc.wr_u32(r), ipc.wr_bool(r)} }

// dec_act reads MSG_ACT (encoded by enc_act_keys/_text/_mouse); the core
// checks the keys, text and mouse event against the session's modes.
dec_act :: proc(r: ^ipc.Wire_Reader) -> (m: Act_Request) {
	m.id = ipc.wr_u32(r)
	kind := ipc.wr_u8(r)
	if kind < u8(Act_Kind.Keys) || kind > u8(Act_Kind.Batch) {
		r.ok = false
		return
	}
	m.kind = Act_Kind(kind)
	switch m.kind {
	case .Keys:
		n := ipc.wr_u32(r)
		if n == 0 || n > ACT_KEYS_MAX {
			r.ok = false
			return
		}
		m.n_keys = int(n)
		for i in 0 ..< m.n_keys do m.keys[i] = dec_act_key(r)
	case .Text:
		m.paste = ipc.wr_bool(r)
		m.text = ipc.wr_str(r)
	case .Mouse:
		m.mouse = dec_act_mouse(r)
	case .Batch:
		n := ipc.wr_u32(r)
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

enc_narrow :: proc(w: ^ipc.Wire_Writer, m: Narrow_Request) {
	enc_contract(w, m.contract)
	ipc.ww_str(w, m.principal)
	ipc.ww_bool(w, m.remote)
}

// dec_narrow: the contract's guests and targets are read into this thread's
// scratch (a decode on another thread leaves them be); a receiver keeps them
// with contract_keep before it reads the next. A body without the 0.11.0
// tails names no principal and stays Local.
dec_narrow :: proc(r: ^ipc.Wire_Reader) -> (m: Narrow_Request) {
	@(thread_local) scratch: Contract_Scratch
	m.contract = dec_contract(r, &scratch)
	if !ipc.wr_done(r) do m.principal = ipc.wr_str(r)
	if !ipc.wr_done(r) do m.remote = ipc.wr_bool(r)
	return
}

enc_guest_start :: proc(w: ^ipc.Wire_Writer, m: Guest_Start_Request) {
	ipc.ww_u32(w, m.pid); ipc.ww_i64(w, m.start_ns); ipc.ww_str(w, m.name)
	enc_contract(w, m.contract)
	ipc.ww_u8(w, m.auth)
}

// dec_guest_start: like dec_narrow, the contract lives in its thread's
// scratch until the receiver keeps it.
dec_guest_start :: proc(r: ^ipc.Wire_Reader) -> (m: Guest_Start_Request) {
	@(thread_local) scratch: Contract_Scratch
	m.pid, m.start_ns, m.name = ipc.wr_u32(r), ipc.wr_i64(r), ipc.wr_str(r)
	m.contract = dec_contract(r, &scratch)
	if !ipc.wr_done(r) do m.auth = ipc.wr_u8(r)
	return
}

enc_client_row :: proc(w: ^ipc.Wire_Writer, m: Client_Row) {
	ipc.ww_u32(w, m.id); ipc.ww_u8(w, u8(m.role)); ipc.ww_bool(w, m.control); ipc.ww_bool(w, m.local)
	ipc.ww_str(w, m.principal); ipc.ww_u32(w, m.idle_s)
	n := min(len(m.attaches), CLIENT_MAX_ATTACHES)
	ipc.ww_u32(w, u32(n))
	for a in m.attaches[:n] {
		ipc.ww_u32(w, a.session); ipc.ww_bool(w, a.observe); ipc.ww_bool(w, a.frames)
	}
	ipc.ww_bool(w, m.remote)
}

// CLIENT_ATTACH_BYTES: a Client_Attach on the wire, u32 session · bool observe · bool frames.
CLIENT_ATTACH_BYTES :: 4 + 1 + 1

// dec_client_row: attaches go to allocator.
dec_client_row :: proc(r: ^ipc.Wire_Reader, allocator := context.temp_allocator) -> (m: Client_Row) {
	m.id, m.role, m.control, m.local = ipc.wr_u32(r), Stream_Role(ipc.wr_u8(r)), ipc.wr_bool(r), ipc.wr_bool(r)
	m.principal, m.idle_s = ipc.wr_str(r), ipc.wr_u32(r)
	n := dec_count(r, CLIENT_ATTACH_BYTES)
	if !r.ok || n > CLIENT_MAX_ATTACHES {
		r.ok = false
		return
	}
	m.attaches = make([]Client_Attach, n, allocator)
	for &a in m.attaches do a = {session = ipc.wr_u32(r), observe = ipc.wr_bool(r), frames = ipc.wr_bool(r)}
	m.remote = ipc.wr_bool(r)
	return
}

enc_client_detach :: proc(w: ^ipc.Wire_Writer, m: Client_Detach_Request) { ipc.ww_u32(w, m.client); ipc.ww_u32(w, m.session) }
dec_client_detach :: proc(r: ^ipc.Wire_Reader) -> Client_Detach_Request { return {ipc.wr_u32(r), ipc.wr_u32(r)} }
