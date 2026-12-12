package conformance_noise

// Noise_XX_25519_ChaChaPoly_SHA256, the handshake termbridge links and pairs
// with, checked against core:crypto/noise (Odin dev-2026-10, "Revision 34").
//
// The Noise Protocol Framework (https://noiseprotocol.org/noise.html, rev 34,
// 2018-07-11) defines the pattern (§7.5 "XX: -> e / <- e, ee, s, es /
// -> s, se") but ships no vectors, so each case is one vector from a
// reference implementation's suite, copied as it stands:
//   cacophony  https://github.com/haskell-cryptography/cacophony
//              vectors/cacophony.txt at 18b7348 (Unlicense)
//   snow       https://github.com/mcginty/snow
//              tests/vectors/snow.txt at d00b360 (Apache-2.0)
// Two implementations that agree byte for byte pin the reading, not one
// library's habits. Messages alternate initiator, responder, initiator, …;
// the first three are the handshake, the rest transport messages (§5).

import "core:crypto/ecdh"
import "core:crypto/noise"
import "core:encoding/hex"
import "core:testing"

PROTOCOL :: "Noise_XX_25519_ChaChaPoly_SHA256"
XX_HANDSHAKE_MESSAGES :: 3

Message :: struct {
	payload, ciphertext: string,
}

Vector :: struct {
	source:                        string,
	prologue:                      string,
	init_static, init_ephemeral:   string,
	resp_static, resp_ephemeral:   string,
	handshake_hash:                string, // "" when the source has none
	messages:                      []Message,
}

CACOPHONY := Vector {
	source         = "cacophony",
	prologue       = "4a6f686e2047616c74",
	init_static    = "e61ef9919cde45dd5f82166404bd08e38bceb5dfdfded0a34c8df7ed542214d1",
	init_ephemeral = "893e28b9dc6ca8d611ab664754b8ceb7bac5117349a4439a6b0569da977c464a",
	resp_static    = "4a3acbfdb163dec651dfa3194dece676d437029c62a408b4c5ea9114246e4893",
	resp_ephemeral = "bbdb4cdbd309f1a1f2e1456967fe288cadd6f712d65dc7b7793d5e63da6b375b",
	handshake_hash = "c8e5f64e846193be2a834104c2a009868d6c9f3bd3c186299888b488b2f1f58e",
	messages       = {
		{"4c756477696720766f6e204d69736573", "ca35def5ae56cec33dc2036731ab14896bc4c75dbb07a61f879f8e3afa4c79444c756477696720766f6e204d69736573"},
		{"4d757272617920526f746862617264", "95ebc60d2b1fa672c1f46a8aa265ef51bfe38e7ccb39ec5be34069f14480884381cbad1f276e038c48378ffce2b65285e08d6b68aaa3629a5a8639392490e5b9bd5269c2f1e4f488ed8831161f19b7815528f8982ffe09be9b5c412f8a0db50f8814c7194e83f23dbd8d162c9326ad"},
		{"462e20412e20486179656b", "c7195ffacac1307ff99046f219750fc47693e23c3cb08b89c2af808b444850a80ae475b9df0f169ae80a89be0865b57f58c9fea0d4ec82a286427402f113e4b6ae769a1d95941d49b25030"},
		{"4361726c204d656e676572", "96763ed773f8e47bb3712f0e29b3060ffc956ffc146cee53d5e1df"},
		{"4a65616e2d426170746973746520536179", "3e40f15f6f3a46ae446b253bf8b1d9ffb6ed9b174d272328ff91a7e2e5c79c07f5"},
		{"457567656e2042f6686d20766f6e2042617765726b", "eb3f3515110702e047a6c9da4478b6ead94873c11c0f2d710ddb3f09fce024b3a58502ae3f"},
	},
}

SNOW := Vector {
	source         = "snow",
	prologue       = "5468657265206973206e6f20726967687420616e642077726f6e672e2054686572652773206f6e6c792066756e20616e6420626f72696e672e",
	init_static    = "7dec208517a3b81a2861d7a71266d5d6dc944c5a8816634a86fe63198a0148ee",
	init_ephemeral = "a32daf21e93c0131495ce1d903181fde81cc46937daaeb990bae7c992709421e",
	resp_static    = "4d0aed5098e3b4ef20357e9f686ce66204c792b358da2e475017d6c485304881",
	resp_ephemeral = "4eece0f195d026db035ff987597c429d3ad3bcc2944df37d649528951b2a27c5",
	messages       = {
		{"d03c489139e645d0711a3c9e810d776b46a84912463fafa87b884eebf242dc34", "f9fa868ba97ab8a2686deccfaad5a484ee10a5bb85e3d1dce015a84797f92818d03c489139e645d0711a3c9e810d776b46a84912463fafa87b884eebf242dc34"},
		{"d8190a92f7dc0c93dbea9118ba8055751fb7c6590c416ffbd419964132b99a85", "8c4e6fdb7d09d501a86f7eca5c234522751706ed409182c05cdf5f827d4dae47b81c6c5f43b025692c24391eefee725c17d8cb0fbe3e4abb8aedf42c4fd2592d4ea48ac08989d6ae8b4adae08b2c34087c808c7aa55a63c02b0fab9e930612336bd43eaea04d3c670a0a146691aa9cc9d357872320dc735dbc48580cffb553db"},
		{"77891b19dcb92ef7c055b672c4a5aa7fdf1c84146b8b303459022729473ce254", "933ca6b5ed60df3df66121f0ab49a09e49efa45c613a86a3cecbf4c535cef2f83f72b42837b18e3572f2fdc2b74c331e2368a545cef54bdca081678ab0e9dd5348122459e0c034c851984d88ce610963d43cde6cfe73a67fbd5a63e8bfca96d0"},
		{"d7efdf988072881941db045a42882433817555128fbf5663e56081712ec7d212", "54ef0ff0629e1aaa7685a2806ab111cba76b52331f2642276736f415868eacb69ab2577f3bda0cbf72f879685f6ed25f"},
		{"dd7bf01a588bafb52c6cfba952e5d8fe35cc2b3f92b4730ae2474615157345ce", "356be70f110306d5c699bb834bb9d58d909e325924dfbec972e406e6f294dc63e1daebefe8a62a334facc8048ab4ad66"},
	},
}

@(private = "file")
_bytes :: proc(t: ^testing.T, s: string) -> []byte {
	b, ok := hex.decode(transmute([]byte)s, context.temp_allocator)
	testing.expectf(t, ok, "bad hex in a vector: %s", s)
	return b
}

@(private = "file")
_private :: proc(t: ^testing.T, k: ^ecdh.Private_Key, s: string) {
	testing.expect(t, ecdh.private_key_set_bytes(k, .X25519, _bytes(t, s)))
}

Party :: struct {
	hs:  noise.Handshake_State,
	cs:  noise.Cipher_States,
	s, e: ecdh.Private_Key,
}

@(private = "file")
_init :: proc(t: ^testing.T, p: ^Party, v: Vector, initiator: bool) -> bool {
	_private(t, &p.s, v.init_static if initiator else v.resp_static)
	_private(t, &p.e, v.init_ephemeral if initiator else v.resp_ephemeral)
	st := noise.handshake_init(&p.hs, initiator, _bytes(t, v.prologue), &p.s, nil, PROTOCOL, nil, &p.e)
	return testing.expectf(t, st == .Ok, "%s: handshake_init %v", v.source, st)
}

// _run plays v between two parties; flip >= 0 changes one byte of that
// message on the wire. ok = every message matched and was read back.
@(private = "file")
_run :: proc(t: ^testing.T, v: Vector, flip := -1, report := true) -> (ok: bool) {
	defer free_all(context.temp_allocator)
	init, resp: Party
	defer {
		noise.handshake_reset(&init.hs); noise.handshake_reset(&resp.hs)
		noise.cipherstates_reset(&init.cs); noise.cipherstates_reset(&resp.cs)
	}
	if !_init(t, &init, v, true) || !_init(t, &resp, v, false) do return false
	ta := context.temp_allocator
	for m, i in v.messages {
		writer, reader := &init, &resp
		if i % 2 == 1 do writer, reader = &resp, &init
		payload := _bytes(t, m.payload)
		wire: []byte
		st: noise.Status
		if i < XX_HANDSHAKE_MESSAGES {
			wire, st = noise.handshake_write_message(&writer.hs, payload, nil, ta)
		} else {
			wire, st = noise.seal_message(&writer.cs, nil, payload, nil, ta)
		}
		if st != .Ok && st != .Handshake_Pending && st != .Handshake_Complete {
			if report do testing.expectf(t, false, "%s message %d: write %v", v.source, i, st)
			return false
		}
		if report && !testing.expectf(t, hex_equal(wire, m.ciphertext), "%s message %d: ciphertext differs", v.source, i) do return false
		if i == flip do wire[len(wire) / 2] ~= 0x01
		got: []byte
		if i < XX_HANDSHAKE_MESSAGES {
			// A caller-owned dst: on a refused message the library frees
			// its own payload with context.allocator, not the allocator it
			// made it with (core/crypto/noise/protocol.odin:960, dev-2026-10).
			got, st = noise.handshake_read_message(&reader.hs, wire, make([]byte, len(wire), ta), ta)
		} else {
			got, st = noise.open_message(&reader.cs, nil, wire, nil, ta)
		}
		if st != .Ok && st != .Handshake_Pending && st != .Handshake_Complete {
			if report do testing.expectf(t, false, "%s message %d: read %v", v.source, i, st)
			return false
		}
		if report && !testing.expectf(t, string(got) == string(payload), "%s message %d: payload differs", v.source, i) do return false
		if i == XX_HANDSHAKE_MESSAGES - 1 {
			if !_split(t, v, &init, report) || !_split(t, v, &resp, report) do return false
		}
	}
	return true
}

@(private = "file")
_split :: proc(t: ^testing.T, v: Vector, p: ^Party, report: bool) -> bool {
	if v.handshake_hash != "" {
		// §11.2: both parties see the same handshake hash h.
		h, st := noise.handshake_hash(&p.hs)
		if report && !testing.expectf(t, st == .Ok && hex_equal(h, v.handshake_hash), "%s: handshake hash %v", v.source, st) do return false
	}
	st := noise.handshake_split(&p.hs, &p.cs)
	return !report || testing.expectf(t, st == .Ok, "%s: split %v", v.source, st)
}

hex_equal :: proc(b: []byte, want: string) -> bool {
	got := hex.encode(b, context.temp_allocator)
	return string(got) == want
}

@(test)
test_xx_cacophony :: proc(t: ^testing.T) {
	_run(t, CACOPHONY)
}

@(test)
test_xx_snow :: proc(t: ^testing.T) {
	_run(t, SNOW)
}

// §5.1 DecryptWithAd: "If an authentication failure occurs in DECRYPT() then
// ... an error is signaled to the caller." One flipped byte in any message
// ends the exchange. The first XX message (-> e) carries no key yet, so its
// change shows one message later: it went into h, and the next DECRYPT fails.
@(test)
test_xx_flipped_byte_refused :: proc(t: ^testing.T) {
	for v in ([]Vector{CACOPHONY, SNOW}) {
		for i in 0 ..< len(v.messages) {
			testing.expectf(t, !_run(t, v, i, false), "%s: message %d with a flipped byte was accepted", v.source, i)
		}
	}
}

// §7.5 XX, §14 Authentication: after the handshake each side holds the
// other's static public key, which termbridge compares with its pin (R1).
@(test)
test_xx_peer_identity :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	v := CACOPHONY
	init, resp: Party
	defer { noise.handshake_reset(&init.hs); noise.handshake_reset(&resp.hs) }
	if !_init(t, &init, v, true) || !_init(t, &resp, v, false) do return
	ta := context.temp_allocator
	m1, _ := noise.handshake_write_message(&init.hs, nil, nil, ta)
	_, _ = noise.handshake_read_message(&resp.hs, m1, nil, ta)
	m2, _ := noise.handshake_write_message(&resp.hs, nil, nil, ta)
	_, _ = noise.handshake_read_message(&init.hs, m2, nil, ta)
	m3, _ := noise.handshake_write_message(&init.hs, nil, nil, ta)
	_, st := noise.handshake_read_message(&resp.hs, m3, nil, ta)
	testing.expect_value(t, st, noise.Status.Handshake_Complete)
	for side in ([]^Party{&init, &resp}) {
		other := &resp if side == &init else &init
		rs, ist := noise.handshake_peer_identity(&side.hs)
		if !testing.expect_value(t, ist, noise.Status.Ok) do continue
		want: [32]byte
		ecdh.private_key_public_bytes(&other.s, want[:])
		got: [32]byte
		ecdh.public_key_bytes(rs, got[:])
		testing.expect(t, got == want)
	}
}
