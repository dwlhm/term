package feature_e2e

import "core:crypto"
import c20p "core:crypto/chacha20poly1305"
import "core:encoding/endian"

FRAME_VERSION :: u8(1)
FRAME_HEADER_SIZE :: 10
FRAME_TAG_SIZE :: 16
FRAME_OVERHEAD :: FRAME_HEADER_SIZE + FRAME_TAG_SIZE
NONCE_SIZE :: 12
DIR_R2L :: u8(0)
DIR_L2R :: u8(1)

E2E_Error :: enum {
	None,
	Bad_Version,
	Truncated,
	Replay,
	Bad_Tag,
	Key_Mismatch,
	Short_Buffer,
}

valid_dir :: proc(dir: u8) -> bool {
	return dir == DIR_R2L || dir == DIR_L2R
}

// AAD is the whole header: version, counter, and direction.
e2e_seal :: proc(s: ^E2E_Session, dir: u8, plaintext: []u8, out: []u8) -> []u8 {
	if s.send_counter == max(u64) || !valid_dir(dir) {
		return nil
	}
	needed := FRAME_OVERHEAD + len(plaintext)
	if len(out) < needed {
		return nil
	}
	counter := s.send_counter + 1

	header: [FRAME_HEADER_SIZE]u8 = ---
	header[0] = FRAME_VERSION
	endian.unchecked_put_u64le(header[1:FRAME_HEADER_SIZE-1], counter)
	header[FRAME_HEADER_SIZE-1] = dir
	copy(out[0:FRAME_HEADER_SIZE], header[:])

	nonce: [NONCE_SIZE]u8
	copy(nonce[4:], header[1:FRAME_HEADER_SIZE-1])

	ctx: c20p.Context
	c20p.init(&ctx, s.send_key[:])
	defer c20p.reset(&ctx)

	tag: [FRAME_TAG_SIZE]u8
	ct := out[FRAME_HEADER_SIZE : needed-FRAME_TAG_SIZE]
	c20p.seal(&ctx, ct, tag[:], nonce[:], header[:], plaintext)
	copy(out[needed-FRAME_TAG_SIZE:needed], tag[:])

	s.send_counter = counter
	return out[:needed]
}

e2e_open :: proc(s: ^E2E_Session, dir: u8, frame, out: []u8) -> ([]u8, E2E_Error) {
	if len(frame) < FRAME_OVERHEAD {
		return nil, .Truncated
	}
	if frame[0] != FRAME_VERSION {
		return nil, .Bad_Version
	}
	if !valid_dir(dir) || frame[FRAME_HEADER_SIZE-1] != dir {
		return nil, .Bad_Tag
	}
	counter := endian.unchecked_get_u64le(frame[1:FRAME_HEADER_SIZE-1])
	if counter <= s.recv_counter {
		return nil, .Replay
	}
	ct_len := len(frame) - FRAME_OVERHEAD
	if len(out) < ct_len {
		return nil, .Short_Buffer
	}

	nonce: [NONCE_SIZE]u8
	copy(nonce[4:], frame[1:FRAME_HEADER_SIZE-1])

	ctx: c20p.Context
	c20p.init(&ctx, s.recv_key[:])
	defer c20p.reset(&ctx)

	ok := c20p.open(
		&ctx,
		out[:ct_len],
		nonce[:],
		frame[:FRAME_HEADER_SIZE],
		frame[FRAME_HEADER_SIZE : FRAME_HEADER_SIZE+ct_len],
		frame[FRAME_HEADER_SIZE+ct_len:],
	)
	if !ok {
		return nil, .Bad_Tag
	}
	s.recv_counter = counter
	return out[:ct_len], .None
}

// e2e_open_from binds a frame to the pinned peer key before any decryption.
e2e_open_from :: proc(s: ^E2E_Session, peer_public: [32]u8, dir: u8, frame, out: []u8) -> ([]u8, E2E_Error) {
	supplied := peer_public
	if crypto.compare_constant_time(supplied[:], s.peer_public[:]) != 1 {
		return nil, .Key_Mismatch
	}
	return e2e_open(s, dir, frame, out)
}
