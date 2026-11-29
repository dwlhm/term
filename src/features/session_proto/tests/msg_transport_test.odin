package feature_session_proto_tests

// The transport's control channel (msg_transport.odin) and NARROW's
// principal tail: each round-trips; a claim over its bound never decodes;
// a NARROW without the tail keeps its principal "".

import "core:strings"
import "core:testing"
import "core:time"
import proto "../"
import ipc "../../../platform/ipc"

@(test)
test_msg_transport_roundtrips :: proc(t: ^testing.T) {
	buf: [8192]u8
	w := ipc.wire_writer(buf[:])
	proto.enc_transport_hello(&w, {version = proto.TRANSPORT_VERSION, link = 0x000700})
	r := ipc.wire_reader(ipc.wire_bytes_written(&w))
	h := proto.dec_transport_hello(&r)
	testing.expect(t, ipc.wr_done(&r) && h.version == proto.TRANSPORT_VERSION && h.link == 0x000700)

	w = ipc.wire_writer(buf[:])
	proto.enc_transport_open(&w, {id = 3, claim = "alice"})
	r = ipc.wire_reader(ipc.wire_bytes_written(&w))
	o := proto.dec_transport_open(&r)
	testing.expect(t, ipc.wr_done(&r) && o.id == 3 && o.claim == "alice")

	w = ipc.wire_writer(buf[:])
	proto.enc_transport_open(&w, {id = 4, claim = strings.repeat("x", proto.TRANSPORT_CLAIM_MAX + 1, context.temp_allocator)})
	r = ipc.wire_reader(ipc.wire_bytes_written(&w))
	_ = proto.dec_transport_open(&r)
	testing.expect(t, !r.ok, "a claim over TRANSPORT_CLAIM_MAX is refused")

	w = ipc.wire_writer(buf[:])
	proto.enc_transport_channel(&w, {id = 3, control = true, create = false})
	r = ipc.wire_reader(ipc.wire_bytes_written(&w))
	ch := proto.dec_transport_channel(&r)
	testing.expect(t, ipc.wr_done(&r) && ch.id == 3 && ch.control && !ch.create)

	w = ipc.wire_writer(buf[:])
	proto.enc_transport_refuse(&w, {id = 5, reason = "unknown"})
	r = ipc.wire_reader(ipc.wire_bytes_written(&w))
	rf := proto.dec_transport_refuse(&r)
	testing.expect(t, ipc.wr_done(&r) && rf.id == 5 && rf.reason == "unknown")

	ids := [1]u32{9}
	sc: proto.Contract_Scratch
	w = ipc.wire_writer(buf[:])
	proto.enc_narrow(&w, {contract = proto.narrow_contract(true, false, false, ids[:], 0, true, &sc), principal = "iroh:abc"})
	r = ipc.wire_reader(ipc.wire_bytes_written(&w))
	n := proto.dec_narrow(&r)
	testing.expect(t, ipc.wr_done(&r) && !n.contract.act.omitted && n.contract.act.rule.sessions.kind == .List && len(n.contract.act.rule.sessions.targets) == 1 && n.contract.act.rule.sessions.targets[0].id == 9 && n.principal == "iroh:abc")
	w = ipc.wire_writer(buf[:])
	proto.enc_narrow(&w, {contract = proto.narrow_contract(false, false, true, nil, 5 * time.Second, false, &sc)})
	r = ipc.wire_reader(ipc.wire_bytes_written(&w))
	n = proto.dec_narrow(&r)
	testing.expect(t, ipc.wr_done(&r) && n.contract.act.omitted && n.contract.observe.rule.sessions.kind == .Any && n.contract.observe.rule.expiry.duration == 5 * time.Second && n.principal == "")
}
