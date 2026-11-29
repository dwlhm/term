package feature_e2e

import base64 "core:encoding/base64"

OSC_PAYLOAD_PREFIX :: "f;"
OSC_PAIR_PREFIX :: "pair;"
OSC_HEADER :: "\x1b]8401;"
OSC_PREFIX :: OSC_HEADER + OSC_PAYLOAD_PREFIX
OSC_SUFFIX :: "\x1b\\"
OSC_MAX_FRAME :: 64 * 1024

// e2e_osc_encode writes ESC ] 8401 ; f ; <base64> ESC \ into out.
e2e_osc_encode :: proc(frame: []u8, out: []u8) -> string {
	needed := len(OSC_PREFIX) + base64.encoded_len(frame) + len(OSC_SUFFIX)
	if len(out) < needed {
		return ""
	}
	copy(out, OSC_PREFIX)
	encoded, err := base64.encode_into_buf(out[len(OSC_PREFIX):], frame)
	if err != nil {
		return ""
	}
	copy(out[len(OSC_PREFIX)+len(encoded):], OSC_SUFFIX)
	return transmute(string)(out[:needed])
}

// e2e_pair_osc_encode writes ESC ] 8401 ; pair ; <base64 32-byte pubkey> ST.
e2e_pair_osc_encode :: proc(public: [32]u8, out: []u8) -> string {
	pub := public
	needed := len(OSC_HEADER) + len(OSC_PAIR_PREFIX) + base64.encoded_len(pub[:]) + len(OSC_SUFFIX)
	if len(out) < needed {
		return ""
	}
	copy(out, OSC_HEADER)
	copy(out[len(OSC_HEADER):], OSC_PAIR_PREFIX)
	encoded, err := base64.encode_into_buf(out[len(OSC_HEADER)+len(OSC_PAIR_PREFIX):], pub[:])
	if err != nil {
		return ""
	}
	copy(out[needed-len(OSC_SUFFIX):], OSC_SUFFIX)
	return transmute(string)(out[:needed])
}

e2e_pair_osc_decode :: proc(payload: string) -> (public: [32]u8, ok: bool) {
	if !strings_has_prefix(payload, OSC_PAIR_PREFIX) {
		return public, false
	}
	body := payload[len(OSC_PAIR_PREFIX):]
	if base64.decoded_len(body) != len(public) {
		return public, false
	}
	_, err := base64.decode_into_buf(public[:], body, options = {.Strict})
	if err != nil {
		return public, false
	}
	return public, true
}

e2e_osc_decode :: proc(payload: string, out: []u8) -> ([]u8, bool) {
	if !strings_has_prefix(payload, OSC_PAYLOAD_PREFIX) {
		return nil, false
	}
	body := payload[len(OSC_PAYLOAD_PREFIX):]
	decoded_len := base64.decoded_len(body)
	if decoded_len == 0 || decoded_len > OSC_MAX_FRAME || len(out) < decoded_len {
		return nil, false
	}
	decoded, err := base64.decode_into_buf(out, body, options = {.Strict})
	if err != nil {
		return nil, false
	}
	return decoded, true
}

strings_has_prefix :: proc(s, prefix: string) -> bool {
	if len(s) < len(prefix) {
		return false
	}
	return s[:len(prefix)] == prefix
}
