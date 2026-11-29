package feature_e2e_tests

import base64 "core:encoding/base64"
import "core:testing"
import e2e ".."

@(test)
test_osc_8401_round_trip :: proc(t: ^testing.T) {
	p := new_pair()
	sealed: [512]u8
	frame := e2e.e2e_seal(&p.alice, e2e.DIR_L2R, bytes("over pty"), sealed[:])

	encoded: [2048]u8
	packet := e2e.e2e_osc_encode(frame, encoded[:])
	testing.expect(t, len(packet) > len(e2e.OSC_PREFIX)+len(e2e.OSC_SUFFIX), "packet has base64 body")
	testing.expect(t, packet[:len(e2e.OSC_PREFIX)] == e2e.OSC_PREFIX, "OSC 8401 f prefix")
	testing.expect(t, packet[len(packet)-len(e2e.OSC_SUFFIX):] == e2e.OSC_SUFFIX, "OSC terminator")

	out: [512]u8
	payload := packet[len(e2e.OSC_HEADER) : len(packet)-len(e2e.OSC_SUFFIX)]
	decoded, ok := e2e.e2e_osc_decode(payload, out[:])
	testing.expect(t, ok, "decode accepted")
	testing.expect(t, len(decoded) == len(frame), "frame length preserved")
	testing.expect(t, decoded[0] == e2e.FRAME_VERSION, "version preserved")

	opened: [512]u8
	got, err := e2e.e2e_open(&p.bob, e2e.DIR_L2R, decoded, opened[:])
	testing.expect_value(t, err, e2e.E2E_Error.None)
	testing.expect(t, string(got) == "over pty", "round trip through OSC")
}

@(test)
test_osc_decode_rejects_bad_payload :: proc(t: ^testing.T) {
	out: [e2e.OSC_MAX_FRAME + 1]u8

	_, ok := e2e.e2e_osc_decode("x;AQID", out[:])
	testing.expect(t, !ok, "wrong payload tag rejected")
	_, ok = e2e.e2e_osc_decode("f;not@base64", out[:])
	testing.expect(t, !ok, "invalid base64 rejected")
	_, ok = e2e.e2e_osc_decode("f;", out[:])
	testing.expect(t, !ok, "empty body rejected")
}

@(test)
test_osc_decode_rejects_oversize_frame :: proc(t: ^testing.T) {
	big := make([]u8, e2e.OSC_MAX_FRAME+1)
	defer delete(big)
	encoded, err := base64.encode(big)
	if err != nil {
		panic("base64 encode failed")
	}
	defer delete(encoded)

	payload_buf := make([]u8, len(e2e.OSC_PAYLOAD_PREFIX)+len(encoded), context.temp_allocator)
	copy(payload_buf, e2e.OSC_PAYLOAD_PREFIX)
	copy(payload_buf[len(e2e.OSC_PAYLOAD_PREFIX):], encoded)
	payload := transmute(string)(payload_buf)
	out: [e2e.OSC_MAX_FRAME + 1]u8
	_, ok := e2e.e2e_osc_decode(payload, out[:])
	testing.expect(t, !ok, "payload above 64 KiB rejected")
}

@(test)
test_osc_8401_pair_payload_round_trip :: proc(t: ^testing.T) {
	kp := e2e.e2e_keypair_new()
	buf: [256]u8
	packet := e2e.e2e_pair_osc_encode(kp.public, buf[:])
	testing.expect(t, len(packet) > 0, "pair packet encoded")
	payload := packet[len(e2e.OSC_HEADER) : len(packet)-len(e2e.OSC_SUFFIX)]
	got, ok := e2e.e2e_pair_osc_decode(payload)
	testing.expect(t, ok, "pair payload decoded")
	testing.expect(t, got == kp.public, "public key preserved")

	wrong: [256]u8
	copy(wrong[:], "f;")
	copy(wrong[2:], payload[len(e2e.OSC_PAIR_PREFIX):])
	_, ok = e2e.e2e_pair_osc_decode(transmute(string)(wrong[:2+len(payload)-len(e2e.OSC_PAIR_PREFIX)]))
	testing.expect(t, !ok, "wrong subcommand rejected")
	_, ok = e2e.e2e_pair_osc_decode(e2e.OSC_PAIR_PREFIX + "AAAA")
	testing.expect(t, !ok, "short public key rejected")
	_, ok = e2e.e2e_pair_osc_decode(e2e.OSC_PAIR_PREFIX + "not@base64")
	testing.expect(t, !ok, "invalid base64 rejected")
}
