package feature_e2e

import "core:crypto"
import "core:crypto/sha2"
import "core:crypto/x25519"

PAIR_CODE_DIGITS :: 6
PAIR_CODE_PREFIX :: "term-e2e pair v1"

E2E_Keypair :: struct {
	public:  [32]u8,
	private: [32]u8,
}

e2e_keypair_new :: proc() -> E2E_Keypair {
	kp: E2E_Keypair
	crypto.rand_bytes(kp.private[:])
	x25519.scalarmult_basepoint(kp.public[:], kp.private[:])
	return kp
}

e2e_shared :: proc(own_private, peer_public: [32]u8) -> (shared: [32]u8, ok: bool) {
	private, peer := own_private, peer_public
	x25519.scalarmult(shared[:], private[:], peer[:])
	if crypto.is_zero_constant_time(shared[:]) == 1 {
		crypto.zero_explicit(&shared, size_of(shared))
		return shared, false
	}
	return shared, true
}

sha256 :: proc(data: []byte) -> [32]u8 {
	out: [32]u8
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, data)
	sha2.final(&ctx, out[:])
	return out
}

// e2e_pair_code is derived from the sorted public keys: both sides compute
// the same six decimal digits without sending a secret over the PTY.
e2e_pair_code :: proc(pub_a, pub_b: [32]u8) -> [6]u8 {
	lo, hi := sorted_pair(pub_a, pub_b)
	input: [16 + 64]u8
	copy(input[0:16], PAIR_CODE_PREFIX)
	copy(input[16:48], lo[:])
	copy(input[48:80], hi[:])

	digest := sha256(input[:])
	value := read_u64_le(digest[0:8]) % 1_000_000

	code: [PAIR_CODE_DIGITS]u8
	divisor := u64(100_000)
	for i in 0..<PAIR_CODE_DIGITS {
		code[i] = '0' + u8((value / divisor) % 10)
		divisor /= 10
	}
	crypto.zero_explicit(&digest, size_of(digest))
	return code
}

e2e_pair_confirm :: proc(code_local, code_typed: [PAIR_CODE_DIGITS]u8) -> bool {
	local, typed := code_local, code_typed
	return crypto.compare_constant_time(local[:], typed[:]) == 1
}

sorted_pair :: proc(a, b: [32]u8) -> (lo, hi: [32]u8) {
	if key_less(a, b) {
		return a, b
	}
	return b, a
}

key_less :: proc(a, b: [32]u8) -> bool {
	for i in 0..<32 {
		if a[i] < b[i] {
			return true
		}
		if a[i] > b[i] {
			return false
		}
	}
	return false
}

read_u64_le :: proc(b: []u8) -> u64 {
	value: u64
	for i in 0..<8 {
		value |= u64(b[i]) << u8(8 * i)
	}
	return value
}
