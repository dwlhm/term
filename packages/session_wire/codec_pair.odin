package session_wire

// Wire codecs for the local pairing messages (msg_pair.odin).

import codec "../ipc/codec"

enc_pair_start_req :: proc(w: ^codec.Wire_Writer, m: Pair_Start_Request) {
	codec.ww_u32(w, m.session)
	codec.ww_str(w, m.name)
}

dec_pair_start_req :: proc(r: ^codec.Wire_Reader) -> (m: Pair_Start_Request) {
	m.session = codec.wr_u32(r)
	m.name = codec.wr_str(r)
	if len(m.name) > PAIR_NAME_MAX do r.ok = false
	return
}

enc_pair_code :: proc(w: ^codec.Wire_Writer, m: Pair_Code_Notice) {
	code := m.code
	codec.ww_u32(w, m.session)
	codec.ww_str(w, m.name)
	codec.ww_bytes(w, code[:])
}

dec_pair_code :: proc(r: ^codec.Wire_Reader) -> (m: Pair_Code_Notice) {
	m.session = codec.wr_u32(r)
	m.name = codec.wr_str(r)
	if len(m.name) > PAIR_NAME_MAX do r.ok = false
	_read_code(r, &m.code)
	return
}

enc_pair_confirm_req :: proc(w: ^codec.Wire_Writer, m: Pair_Confirm_Request) {
	code := m.code
	codec.ww_u32(w, m.session)
	codec.ww_bool(w, m.ok)
	codec.ww_bytes(w, code[:])
}

dec_pair_confirm_req :: proc(r: ^codec.Wire_Reader) -> (m: Pair_Confirm_Request) {
	m.session, m.ok = codec.wr_u32(r), codec.wr_bool(r)
	_read_code(r, &m.code)
	return
}

enc_pair_result :: proc(w: ^codec.Wire_Writer, m: Pair_Result) {
	remote, local_public, local_private := m.remote_public, m.local_public, m.local_private
	codec.ww_u32(w, m.session)
	codec.ww_str(w, m.name)
	codec.ww_bool(w, m.ok)
	codec.ww_bytes(w, remote[:])
	codec.ww_bytes(w, local_public[:])
	codec.ww_bytes(w, local_private[:])
}

dec_pair_result :: proc(r: ^codec.Wire_Reader) -> (m: Pair_Result) {
	m.session = codec.wr_u32(r)
	m.name = codec.wr_str(r)
	m.ok = codec.wr_bool(r)
	if len(m.name) > PAIR_NAME_MAX do r.ok = false
	_read_key(r, &m.remote_public)
	_read_key(r, &m.local_public)
	_read_key(r, &m.local_private)
	return
}

@(private = "file")
_read_key :: proc(r: ^codec.Wire_Reader, key: ^[32]u8) {
	b := codec.wr_bytes(r)
	if len(b) != len(key) {
		r.ok = false
		return
	}
	copy(key[:], b)
}

@(private = "file")
_read_code :: proc(r: ^codec.Wire_Reader, out: ^[PAIR_CODE_DIGITS]u8) {
	b := codec.wr_bytes(r)
	if len(b) != PAIR_CODE_DIGITS {
		r.ok = false
		return
	}
	copy(out[:], b)
}
