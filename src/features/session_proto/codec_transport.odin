package feature_session_proto

import ipc "../../../packages/ipc"

enc_transport_hello :: proc(w: ^ipc.Wire_Writer, m: Transport_Hello) { ipc.ww_u32(w, m.version); ipc.ww_u32(w, m.link) }
dec_transport_hello :: proc(r: ^ipc.Wire_Reader) -> Transport_Hello { return {ipc.wr_u32(r), ipc.wr_u32(r)} }

enc_transport_open :: proc(w: ^ipc.Wire_Writer, m: Transport_Open) { ipc.ww_u32(w, m.id); ipc.ww_str(w, m.claim) }
dec_transport_open :: proc(r: ^ipc.Wire_Reader) -> (m: Transport_Open) {
	m.id = ipc.wr_u32(r)
	m.claim = ipc.wr_str(r)
	if len(m.claim) > TRANSPORT_CLAIM_MAX do r.ok = false
	return
}

enc_transport_channel :: proc(w: ^ipc.Wire_Writer, m: Transport_Channel) {
	ipc.ww_u32(w, m.id); ipc.ww_bool(w, m.control); ipc.ww_bool(w, m.create)
}
dec_transport_channel :: proc(r: ^ipc.Wire_Reader) -> Transport_Channel { return {ipc.wr_u32(r), ipc.wr_bool(r), ipc.wr_bool(r)} }

enc_transport_refuse :: proc(w: ^ipc.Wire_Writer, m: Transport_Refuse) { ipc.ww_u32(w, m.id); ipc.ww_str(w, m.reason) }
dec_transport_refuse :: proc(r: ^ipc.Wire_Reader) -> (m: Transport_Refuse) {
	m.id = ipc.wr_u32(r)
	m.reason = ipc.wr_str(r)
	return
}
