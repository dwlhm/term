package feature_e2e_tests

import "core:crypto"
import c20p "core:crypto/chacha20poly1305"
import hkdf "core:crypto/hkdf"
import hash "core:crypto/hash"
import "core:testing"
import e2e ".."

@(test)
test_rfc5869_case1_hkdf_sha256 :: proc(t: ^testing.T) {
	ikm := must_hex(RFC5869_IKM)
	salt := must_hex(RFC5869_SALT)
	info := must_hex(RFC5869_INFO)
	want := must_hex(RFC5869_OKM)

	okm: [42]u8
	hkdf.extract_and_expand(hash.Algorithm.SHA256, salt, ikm, info, okm[:])
	testing.expect(t, crypto.compare_constant_time(okm[:], want) == 1, "RFC 5869 case 1 OKM")
}

@(test)
test_rfc8439_2_8_2_aead :: proc(t: ^testing.T) {
	key := must_hex(RFC8439_KEY)
	nonce := must_hex(RFC8439_NONCE)
	aad := must_hex(RFC8439_AAD)
	plain := must_hex(RFC8439_PLAINTEXT)
	want_ct := must_hex(RFC8439_CIPHERTEXT)
	want_tag := must_hex(RFC8439_TAG)

	ct := make([]u8, len(want_ct), context.temp_allocator)
	tag: [16]u8
	ctx: c20p.Context
	c20p.init(&ctx, key)
	defer c20p.reset(&ctx)
	c20p.seal(&ctx, ct, tag[:], nonce, aad, plain)

	testing.expect(t, crypto.compare_constant_time(ct, want_ct) == 1, "RFC 8439 ciphertext")
	testing.expect(t, crypto.compare_constant_time(tag[:], want_tag) == 1, "RFC 8439 tag")

	got := make([]u8, len(plain), context.temp_allocator)
	ok := c20p.open(&ctx, got, nonce, aad, ct, tag[:])
	testing.expect(t, ok, "RFC 8439 open")
	testing.expect(t, crypto.compare_constant_time(got, plain) == 1, "RFC 8439 plaintext")
}

@(test)
test_session_keys_sorted_and_directional :: proc(t: ^testing.T) {
	alice := e2e.e2e_keypair_new()
	bob := e2e.e2e_keypair_new()
	shared, ok := e2e.e2e_shared(alice.private, bob.public)
	testing.expect(t, ok, "shared secret")

	initiator := e2e.e2e_session(shared, alice.public, bob.public, true)
	responder := e2e.e2e_session(shared, bob.public, alice.public, false)
	testing.expect(t, initiator.send_key == responder.recv_key, "c2s key matches")
	testing.expect(t, initiator.recv_key == responder.send_key, "s2c key matches")
	testing.expect(t, initiator.send_key != initiator.recv_key, "directions are independent")
	testing.expect(t, initiator.peer_public == bob.public, "peer key pinned")
}
