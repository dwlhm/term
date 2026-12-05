package feature_e2e_tests

import "core:crypto"
import "core:crypto/x25519"
import "core:testing"
import e2e ".."

@(test)
test_rfc7748_5_2_scalarmult :: proc(t: ^testing.T) {
	scalar := must_hex(RFC7748_5_2_SCALAR)
	point := must_hex(RFC7748_5_2_POINT)
	want := must_hex(RFC7748_5_2_RESULT)

	got: [32]u8
	x25519.scalarmult(got[:], scalar, point)
	testing.expect(t, crypto.compare_constant_time(got[:], want) == 1, "RFC 7748 5.2 scalar mult")
}

@(test)
test_rfc7748_6_1_shared :: proc(t: ^testing.T) {
	alice_private := to_key(must_hex(RFC7748_ALICE_PRIVATE))
	bob_private := to_key(must_hex(RFC7748_BOB_PRIVATE))
	alice_public := must_hex(RFC7748_ALICE_PUBLIC)
	bob_public := must_hex(RFC7748_BOB_PUBLIC)
	want := must_hex(RFC7748_SHARED)

	shared_ab, ok_ab := e2e.e2e_shared(alice_private, to_key(bob_public))
	shared_ba, ok_ba := e2e.e2e_shared(bob_private, to_key(alice_public))
	testing.expect(t, ok_ab && ok_ba, "both sides derive a shared secret")
	testing.expect(t, crypto.compare_constant_time(shared_ab[:], want) == 1, "RFC 7748 6.1 alice->bob")
	testing.expect(t, crypto.compare_constant_time(shared_ba[:], want) == 1, "RFC 7748 6.1 bob->alice")
}

@(test)
test_low_order_peer_rejected :: proc(t: ^testing.T) {
	private := to_key(must_hex(RFC7748_ALICE_PRIVATE))
	zero: [32]u8

	shared, ok := e2e.e2e_shared(private, zero)
	testing.expect(t, !ok, "all-zero shared secret is rejected")
	testing.expect(t, crypto.compare_constant_time(shared[:], zero[:]) == 1, "rejected secret is zeroed")
}

@(test)
test_E_I7_pair_code_symmetric_and_confirm :: proc(t: ^testing.T) {
	alice := e2e.e2e_keypair_new()
	bob := e2e.e2e_keypair_new()
	code_ab := e2e.e2e_pair_code(alice.public, bob.public)
	code_ba := e2e.e2e_pair_code(bob.public, alice.public)
	testing.expect(t, code_ab == code_ba, "code is symmetric")
	testing.expect(t, e2e.e2e_pair_confirm(code_ab, code_ba), "matching code confirms")
	typed := code_ab
	typed[3] = '0' + ((typed[3] - '0' + 1) % 10)
	testing.expect(t, !e2e.e2e_pair_confirm(code_ab, typed), "different code is refused")
}

@(test)
test_E_I7_pair_code_resists_mitm_sample :: proc(t: ^testing.T) {
	alice := e2e.e2e_keypair_new()
	bob := e2e.e2e_keypair_new()
	original := e2e.e2e_pair_code(alice.public, bob.public)

	attacker: [32]u8
	collisions := 0
	for _ in 0..<1000 {
		crypto.rand_bytes(attacker[:])
		code := e2e.e2e_pair_code(attacker, bob.public)
		if code == original {
			collisions += 1
		}
	}
	// Independent 6-digit codes: P(>=1 match in 1000) ~= 1000/10^6 = 0.1%.
	testing.expect_value(t, collisions, 0)
}
