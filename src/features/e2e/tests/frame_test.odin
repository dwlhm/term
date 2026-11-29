package feature_e2e_tests

import "core:crypto"
import c20p "core:crypto/chacha20poly1305"
import "core:testing"
import e2e ".."

Pair :: struct {
	alice: e2e.E2E_Session,
	bob:   e2e.E2E_Session,
}

new_pair :: proc() -> Pair {
	alice := e2e.e2e_keypair_new()
	bob := e2e.e2e_keypair_new()
	shared, ok := e2e.e2e_shared(alice.private, bob.public)
	if !ok {
		panic("shared secret failed")
	}
	return Pair{
		alice = e2e.e2e_session(shared, alice.public, bob.public, true),
		bob = e2e.e2e_session(shared, bob.public, alice.public, false),
	}
}

expect_error :: proc(t: ^testing.T, s: ^e2e.E2E_Session, frame: []u8, want: e2e.E2E_Error) {
	out: [1024]u8
	_, err := e2e.e2e_open(s, e2e.DIR_L2R, frame, out[:])
	testing.expect_value(t, err, want)
}

@(test)
test_round_trip_both_directions :: proc(t: ^testing.T) {
	p := new_pair()
	buf: [1024]u8
	out: [1024]u8

	c2s := e2e.e2e_seal(&p.alice, e2e.DIR_L2R, bytes("ping"), buf[:])
	got, err := e2e.e2e_open(&p.bob, e2e.DIR_L2R, c2s, out[:])
	testing.expect_value(t, err, e2e.E2E_Error.None)
	testing.expect(t, string(got) == "ping", "c2s plaintext")
	testing.expect_value(t, p.bob.recv_counter, u64(1))

	s2c := e2e.e2e_seal(&p.bob, e2e.DIR_R2L, bytes("pong"), buf[:])
	got, err = e2e.e2e_open(&p.alice, e2e.DIR_R2L, s2c, out[:])
	testing.expect_value(t, err, e2e.E2E_Error.None)
	testing.expect(t, string(got) == "pong", "s2c plaintext")
	testing.expect_value(t, p.alice.send_counter, u64(1))
	testing.expect_value(t, p.alice.recv_counter, u64(1))
}

@(test)
test_E_I2_replay_same_frame_rejected :: proc(t: ^testing.T) {
	p := new_pair()
	buf: [1024]u8
	frame := e2e.e2e_seal(&p.alice, e2e.DIR_L2R, bytes("once"), buf[:])

	expect_error(t, &p.bob, frame, e2e.E2E_Error.None)
	testing.expect_value(t, p.bob.recv_counter, u64(1))
	expect_error(t, &p.bob, frame, e2e.E2E_Error.Replay)
	testing.expect_value(t, p.bob.recv_counter, u64(1))
}

@(test)
test_E_I2_reorder_rejected :: proc(t: ^testing.T) {
	p := new_pair()
	buf1: [256]u8
	buf2: [256]u8
	buf3: [256]u8
	_ = e2e.e2e_seal(&p.alice, e2e.DIR_L2R, bytes("one"), buf1[:])
	frame2 := e2e.e2e_seal(&p.alice, e2e.DIR_L2R, bytes("two"), buf2[:])
	frame3 := e2e.e2e_seal(&p.alice, e2e.DIR_L2R, bytes("three"), buf3[:])

	expect_error(t, &p.bob, frame3, e2e.E2E_Error.None)
	expect_error(t, &p.bob, frame2, e2e.E2E_Error.Replay)
	testing.expect_value(t, p.bob.recv_counter, u64(3))
}

@(test)
test_E_I2_bad_tag_does_not_advance_counter :: proc(t: ^testing.T) {
	p := new_pair()
	buf1: [256]u8
	buf2: [256]u8
	out: [256]u8
	frame1 := e2e.e2e_seal(&p.alice, e2e.DIR_L2R, bytes("one"), buf1[:])
	expect_error(t, &p.bob, frame1, e2e.E2E_Error.None)
	frame2 := e2e.e2e_seal(&p.alice, e2e.DIR_L2R, bytes("two"), buf2[:])

	bad: [256]u8
	copy(bad[:], frame2)
	bad[len(frame2)-1] ~= 1
	expect_error(t, &p.bob, bad[:len(frame2)], e2e.E2E_Error.Bad_Tag)
	testing.expect_value(t, p.bob.recv_counter, u64(1))

	got, err := e2e.e2e_open(&p.bob, e2e.DIR_L2R, frame2, out[:])
	testing.expect_value(t, err, e2e.E2E_Error.None)
	testing.expect(t, string(got) == "two", "same counter accepted after failed tag")
}

@(test)
test_E_I2_tamper_ct_and_counter :: proc(t: ^testing.T) {
	p := new_pair()
	buf: [256]u8
	frame := e2e.e2e_seal(&p.alice, e2e.DIR_L2R, bytes("secret"), buf[:])

	bad: [256]u8
	copy(bad[:], frame)
	bad[e2e.FRAME_HEADER_SIZE] ~= 1
	expect_error(t, &p.bob, bad[:len(frame)], e2e.E2E_Error.Bad_Tag)
	testing.expect_value(t, p.bob.recv_counter, u64(0))

	copy(bad[:], frame)
	bad[1] = 2
	expect_error(t, &p.bob, bad[:len(frame)], e2e.E2E_Error.Bad_Tag)
	expect_error(t, &p.bob, frame, e2e.E2E_Error.None)
}

@(test)
test_E_I1_only_pinned_key_authenticates :: proc(t: ^testing.T) {
	p := new_pair()
	buf: [256]u8
	out: [256]u8

	rogue := p.alice
	rogue.send_key[0] ~= 0x40
	forged := e2e.e2e_seal(&rogue, e2e.DIR_L2R, bytes("inject"), buf[:])
	expect_error(t, &p.bob, forged, e2e.E2E_Error.Bad_Tag)
	testing.expect_value(t, p.bob.recv_counter, u64(0))

	genuine := e2e.e2e_seal(&p.alice, e2e.DIR_L2R, bytes("hello"), buf[:])
	got, err := e2e.e2e_open(&p.bob, e2e.DIR_L2R, genuine, out[:])
	testing.expect_value(t, err, e2e.E2E_Error.None)
	testing.expect(t, string(got) == "hello", "pinned peer frame accepted")
}

@(test)
test_E_I3_peer_key_change_rejected :: proc(t: ^testing.T) {
	p := new_pair()
	buf: [256]u8
	out: [256]u8
	frame := e2e.e2e_seal(&p.alice, e2e.DIR_L2R, bytes("bound"), buf[:])

	attacker := e2e.e2e_keypair_new()
	_, err := e2e.e2e_open_from(&p.bob, attacker.public, e2e.DIR_L2R, frame, out[:])
	testing.expect_value(t, err, e2e.E2E_Error.Key_Mismatch)
	testing.expect_value(t, p.bob.recv_counter, u64(0))

	got, err2 := e2e.e2e_open_from(&p.bob, p.bob.peer_public, e2e.DIR_L2R, frame, out[:])
	testing.expect_value(t, err2, e2e.E2E_Error.None)
	testing.expect(t, string(got) == "bound", "pinned peer still accepted")
}

@(test)
test_E_I7_aad_is_version_counter_dir :: proc(t: ^testing.T) {
	key := to_key(must_hex(RFC8439_KEY))
	s: e2e.E2E_Session
	s.send_key = key
	buf: [256]u8
	frame := e2e.e2e_seal(&s, e2e.DIR_L2R, bytes("dir"), buf[:])
	testing.expect(t, len(frame) == e2e.FRAME_OVERHEAD+3, "frame length")

	header := [e2e.FRAME_HEADER_SIZE]u8{1, 1, 0, 0, 0, 0, 0, 0, 0, 1}
	nonce := [e2e.NONCE_SIZE]u8{0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0}
	want_ct: [3]u8
	want_tag: [e2e.FRAME_TAG_SIZE]u8
	ctx: c20p.Context
	c20p.init(&ctx, key[:])
	defer c20p.reset(&ctx)
	c20p.seal(&ctx, want_ct[:], want_tag[:], nonce[:], header[:], bytes("dir"))
	testing.expect(t, crypto.compare_constant_time(frame[e2e.FRAME_HEADER_SIZE:e2e.FRAME_HEADER_SIZE+3], want_ct[:]) == 1, "ciphertext binds AAD")
	testing.expect(t, crypto.compare_constant_time(frame[len(frame)-e2e.FRAME_TAG_SIZE:], want_tag[:]) == 1, "tag binds dir")

	out: [256]u8
	flipped: [256]u8
	copy(flipped[:], frame)
	flipped[e2e.FRAME_HEADER_SIZE-1] = e2e.DIR_R2L
	_, err := e2e.e2e_open(&s, e2e.DIR_R2L, flipped[:len(frame)], out[:])
	testing.expect_value(t, err, e2e.E2E_Error.Bad_Tag)
	_, err = e2e.e2e_open(&s, e2e.DIR_L2R, flipped[:len(frame)], out[:])
	testing.expect_value(t, err, e2e.E2E_Error.Bad_Tag)
	testing.expect_value(t, s.recv_counter, u64(0))
}

@(test)
test_bad_version_truncated_and_overflow :: proc(t: ^testing.T) {
	p := new_pair()
	buf: [256]u8
	frame := e2e.e2e_seal(&p.alice, e2e.DIR_L2R, bytes("v"), buf[:])

	bad: [256]u8
	copy(bad[:], frame)
	bad[0] = 2
	expect_error(t, &p.bob, bad[:len(frame)], e2e.E2E_Error.Bad_Version)
	expect_error(t, &p.bob, frame[:e2e.FRAME_OVERHEAD-1], e2e.E2E_Error.Truncated)
	testing.expect_value(t, p.bob.recv_counter, u64(0))

	p.alice.send_counter = max(u64)
	out: [256]u8
	testing.expect(t, len(e2e.e2e_seal(&p.alice, e2e.DIR_L2R, bytes("x"), out[:])) == 0, "overflow refused")
	testing.expect_value(t, p.alice.send_counter, max(u64))
}
