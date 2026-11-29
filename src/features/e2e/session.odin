package feature_e2e

import "core:crypto"
import hkdf "core:crypto/hkdf"
import hash "core:crypto/hash"

INFO_C2S :: "term-e2e v1 c2s"
INFO_S2C :: "term-e2e v1 s2c"
KEY_SIZE :: 32

E2E_Session :: struct {
	send_key:     [KEY_SIZE]u8,
	recv_key:     [KEY_SIZE]u8,
	peer_public:  [32]u8,
	send_counter: u64,
	recv_counter: u64,
}

// e2e_session derives independent directional keys. The initiator sends c2s.
e2e_session :: proc(shared, own_public, peer_public: [32]u8, initiator: bool) -> E2E_Session {
	lo, hi := sorted_pair(own_public, peer_public)
	salt_input: [64]u8
	copy(salt_input[0:32], lo[:])
	copy(salt_input[32:64], hi[:])
	salt := sha256(salt_input[:])

	s: E2E_Session
	s.peer_public = peer_public
	c2s := derive_key(salt[:], shared, INFO_C2S)
	s2c := derive_key(salt[:], shared, INFO_S2C)
	if initiator {
		s.send_key, s.recv_key = c2s, s2c
	} else {
		s.send_key, s.recv_key = s2c, c2s
	}
	crypto.zero_explicit(&c2s, size_of(c2s))
	crypto.zero_explicit(&s2c, size_of(s2c))
	return s
}

derive_key :: proc(salt: []u8, shared: [KEY_SIZE]u8, info: string) -> [KEY_SIZE]u8 {
	key: [KEY_SIZE]u8
	ikm := shared
	hkdf.extract_and_expand(hash.Algorithm.SHA256, salt, ikm[:], transmute([]byte)(info), key[:])
	return key
}
