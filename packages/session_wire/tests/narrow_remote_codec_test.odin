package session_wire_tests

// NARROW 0.11.0 appends str principal (empty allowed) and bool remote. A body
// without those tails keeps the old meaning: no principal, Local connection.

import "core:testing"
import "core:time"
import proto "../"
import codec "../../ipc/codec"

@(test)
test_narrow_remote_roundtrips :: proc(t: ^testing.T) {
	scratch: proto.Contract_Scratch
	ids := [1]u32{7}
	c := proto.narrow_contract(false, false, false, ids[:], 0, true, &scratch)
	principals := [?]string{"ssh:guest", "", ""}
	remotes := [?]bool{true, true, false}
	for i := 0; i < len(principals); i += 1 {
		buf: [4096]u8
		w := codec.wire_writer(buf[:])
		proto.enc_narrow(&w, {contract = c, principal = principals[i], remote = remotes[i]})
		r := codec.wire_reader(codec.wire_bytes_written(&w))
		m := proto.dec_narrow(&r)
		if !testing.expect(t, codec.wr_done(&r), "both tails are read") do continue
		testing.expectf(t, m.principal == principals[i] && m.remote == remotes[i], "case %d: got %q, remote %v", i, m.principal, m.remote)
		expect := proto.Expiry_Field{use_limit = .Unlimited, local_only = true}
		testing.expect(t, m.contract.observe.rule.expiry == expect, "local-only expiry survived")
		testing.expect(t, proto.contract_allows(m.contract, proto.Guest_Req{cls = .Observe, session_id = 7, target_own = true}, .Local))
		testing.expect(t, !proto.contract_allows(m.contract, proto.Guest_Req{cls = .Observe, session_id = 7, target_own = true}, .Remote))
	}
}

@(test)
test_narrow_without_remote_tail_stays_local :: proc(t: ^testing.T) {
	scratch: proto.Contract_Scratch
	c := proto.narrow_contract(true, false, false, nil, 5 * time.Second, false, &scratch)
	nameds := [?]bool{false, true}
	for named in nameds {
		buf: [4096]u8
		w := codec.wire_writer(buf[:])
		proto.enc_contract(&w, c)
		if named do codec.ww_str(&w, "old:principal")
		r := codec.wire_reader(codec.wire_bytes_written(&w))
		m := proto.dec_narrow(&r)
		testing.expect(t, codec.wr_done(&r) && !m.remote, "no remote tail means Local")
		testing.expect_value(t, m.principal, "old:principal" if named else "")
		testing.expect_value(t, m.contract.observe.rule.expiry.duration, 5 * time.Second)
	}
}

@(test)
test_client_row_remote_roundtrip :: proc(t: ^testing.T) {
	attaches := [1]proto.Client_Attach{{session = 4, observe = true, frames = false}}
	buf: [512]u8
	w := codec.wire_writer(buf[:])
	proto.enc_client_row(&w, {id = 9, role = .Cli, control = false, local = false, principal = "ssh:guest", idle_s = 2, attaches = attaches[:], remote = true})
	r := codec.wire_reader(codec.wire_bytes_written(&w))
	row := proto.dec_client_row(&r)
	testing.expect(t, codec.wr_done(&r), "the remote tail is read")
	testing.expect(t, row.remote && row.principal == "ssh:guest" && len(row.attaches) == 1)
}
