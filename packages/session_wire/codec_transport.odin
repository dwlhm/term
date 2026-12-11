package session_wire

import codec "../ipc/codec"

enc_transport_hello :: proc(w: ^codec.Wire_Writer, m: Transport_Hello) { codec.ww_u32(w, m.version); codec.ww_u32(w, m.link) }
dec_transport_hello :: proc(r: ^codec.Wire_Reader) -> Transport_Hello { return {codec.wr_u32(r), codec.wr_u32(r)} }

enc_transport_open :: proc(w: ^codec.Wire_Writer, m: Transport_Open) { codec.ww_u32(w, m.id); codec.ww_str(w, m.claim) }
dec_transport_open :: proc(r: ^codec.Wire_Reader) -> (m: Transport_Open) {
	m.id = codec.wr_u32(r)
	m.claim = codec.wr_str(r)
	if len(m.claim) > TRANSPORT_CLAIM_MAX do r.ok = false
	return
}

enc_transport_channel :: proc(w: ^codec.Wire_Writer, m: Transport_Channel) {
	codec.ww_u32(w, m.id); codec.ww_bool(w, m.control); codec.ww_bool(w, m.create)
}
dec_transport_channel :: proc(r: ^codec.Wire_Reader) -> Transport_Channel { return {codec.wr_u32(r), codec.wr_bool(r), codec.wr_bool(r)} }

enc_transport_refuse :: proc(w: ^codec.Wire_Writer, m: Transport_Refuse) { codec.ww_u32(w, m.id); codec.ww_str(w, m.reason) }
dec_transport_refuse :: proc(r: ^codec.Wire_Reader) -> (m: Transport_Refuse) {
	m.id = codec.wr_u32(r)
	m.reason = codec.wr_str(r)
	return
}
