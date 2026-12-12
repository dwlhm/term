package cli

// termd bridge-stream answers a peer client's first frame the way the core
// answers it (docs/PROTOCOL.md "Handshake"), and gives a peer without a usable
// grant a contract that allows nothing (law R2). The real run with a core is
// scripts/transport/bridge_stream_test.py (make check-bridge-stream).

import "core:testing"
import proto "../../../packages/session_wire"
import plat_ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"

@(private = "file")
_hello_payload :: proc(buf: []u8, v: codec.Version, role: proto.Stream_Role) -> []u8 {
	return plat_ipc.hello_encode(buf, v, u8(role))
}

@(test)
test_bridge_hello_judge_matches_the_core :: proc(t: ^testing.T) {
	b: [8][plat_ipc.HELLO_MAX]u8 // one per case: a payload is a view into its buffer
	v := proto.SESSION_VERSION
	other_minor := codec.Version{v.major, v.minor + 1, 0}
	other_patch := codec.Version{v.major, v.minor, v.patch + 1}
	Case :: struct {
		name:    string,
		kind:    u8,
		channel: u32,
		payload: []u8,
		want:    Bridge_Hello_Verdict,
	}
	cases := []Case{
		{"a client", proto.MSG_HELLO, 0, _hello_payload(b[0][:], v, .Cli), .Accept},
		{"a viewer", proto.MSG_HELLO, 0, _hello_payload(b[1][:], v, .Viewer), .Accept},
		{"another patch", proto.MSG_HELLO, 0, _hello_payload(b[2][:], other_patch, .Cli), .Accept},
		{"another minor", proto.MSG_HELLO, 0, _hello_payload(b[3][:], other_minor, .Cli), .Refuse_Version},
		{"the core's role", proto.MSG_HELLO, 0, _hello_payload(b[4][:], v, .Core), .Refuse_Role},
		{"not a HELLO", proto.MSG_LIST, 0, _hello_payload(b[5][:], v, .Cli), .Drop},
		{"another channel", proto.MSG_HELLO, 1, _hello_payload(b[6][:], v, .Cli), .Drop},
		{"a cut HELLO", proto.MSG_HELLO, 0, _hello_payload(b[7][:], v, .Cli)[:5], .Drop},
	}
	for c in cases {
		got, _ := bridge_hello_judge(c.kind, c.channel, c.payload)
		testing.expectf(t, got == c.want, "%s: got %v, want %v", c.name, got, c.want)
	}
}

@(test)
test_bridge_contract_nothing_allows_nothing :: proc(t: ^testing.T) {
	c := proto.contract_nothing()
	testing.expect(t, len(c.guests) == 0)
	testing.expect(t, c.spawn.omitted && c.observe.omitted && c.act.omitted && c.kill.omitted && c.shape.omitted)
}
