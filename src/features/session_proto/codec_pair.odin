package feature_session_proto

// Wire codecs for the local pairing messages (msg_pair.odin).

import ipc "../../../packages/ipc"

enc_pair_start_req :: proc(w: ^ipc.Wire_Writer, m: Pair_Start_Request) {
	ipc.ww_u32(w, m.session)
	ipc.ww_str(w, m.name)
}

dec_pair_start_req :: proc(r: ^ipc.Wire_Reader) -> (m: Pair_Start_Request) {
	m.session = ipc.wr_u32(r)
	m.name = ipc.wr_str(r)
	if len(m.name) > PAIR_NAME_MAX do r.ok = false
	return
}

enc_pair_code :: proc(w: ^ipc.Wire_Writer, m: Pair_Code_Notice) {
	code := m.code
	ipc.ww_u32(w, m.session)
	ipc.ww_str(w, m.name)
	ipc.ww_bytes(w, code[:])
}

dec_pair_code :: proc(r: ^ipc.Wire_Reader) -> (m: Pair_Code_Notice) {
	m.session = ipc.wr_u32(r)
	m.name = ipc.wr_str(r)
	if len(m.name) > PAIR_NAME_MAX do r.ok = false
	_read_code(r, &m.code)
	return
}

enc_pair_confirm_req :: proc(w: ^ipc.Wire_Writer, m: Pair_Confirm_Request) {
	code := m.code
	ipc.ww_u32(w, m.session)
	ipc.ww_bool(w, m.ok)
	ipc.ww_bytes(w, code[:])
}

dec_pair_confirm_req :: proc(r: ^ipc.Wire_Reader) -> (m: Pair_Confirm_Request) {
	m.session, m.ok = ipc.wr_u32(r), ipc.wr_bool(r)
	_read_code(r, &m.code)
	return
}

enc_pair_result :: proc(w: ^ipc.Wire_Writer, m: Pair_Result) {
	remote, local_public, local_private := m.remote_public, m.local_public, m.local_private
	ipc.ww_u32(w, m.session)
	ipc.ww_str(w, m.name)
	ipc.ww_bool(w, m.ok)
	ipc.ww_bytes(w, remote[:])
	ipc.ww_bytes(w, local_public[:])
	ipc.ww_bytes(w, local_private[:])
}

dec_pair_result :: proc(r: ^ipc.Wire_Reader) -> (m: Pair_Result) {
	m.session = ipc.wr_u32(r)
	m.name = ipc.wr_str(r)
	m.ok = ipc.wr_bool(r)
	if len(m.name) > PAIR_NAME_MAX do r.ok = false
	_read_key(r, &m.remote_public)
	_read_key(r, &m.local_public)
	_read_key(r, &m.local_private)
	return
}

@(private = "file")
_read_key :: proc(r: ^ipc.Wire_Reader, key: ^[32]u8) {
	b := ipc.wr_bytes(r)
	if len(b) != len(key) {
		r.ok = false
		return
	}
	copy(key[:], b)
}

@(private = "file")
_read_code :: proc(r: ^ipc.Wire_Reader, out: ^[PAIR_CODE_DIGITS]u8) {
	b := ipc.wr_bytes(r)
	if len(b) != PAIR_CODE_DIGITS {
		r.ok = false
		return
	}
	copy(out[:], b)
}
