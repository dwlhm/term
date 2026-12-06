package terminal_extension

// OSC 8401 is Term's in-band E2E channel. Only `pair` carries unauthenticated
// data: a public key. It never schedules an effect; the core decides whether
// a pairing is active before using the key.
import base64 "core:encoding/base64"
import "core:strings"

OSC_TERM_E2E :: 8401
OSC_E2E_PAIR_PREFIX :: "pair;"
E2E_PUBLIC_SIZE :: 32

E2E_Pair_Sink :: #type proc(user_data: rawptr, public: [E2E_PUBLIC_SIZE]u8)

E2E_Pair_Context :: struct {
	sink:      E2E_Pair_Sink,
	user_data: rawptr,
	discarded: u32,
}

osc_8401_handler :: proc(user_data: rawptr, osc_id: int, payload: string, term: rawptr, _: string) -> bool {
	ctx := (^E2E_Pair_Context)(user_data)
	if ctx == nil || osc_id != OSC_TERM_E2E {
		return false
	}
	if !strings.has_prefix(payload, OSC_E2E_PAIR_PREFIX) {
		ctx.discarded += 1
		return true
	}
	body := payload[len(OSC_E2E_PAIR_PREFIX):]
	if base64.decoded_len(body) != E2E_PUBLIC_SIZE {
		ctx.discarded += 1
		return true
	}
	public: [E2E_PUBLIC_SIZE]u8
	_, err := base64.decode_into_buf(public[:], body, options = {.Strict})
	if err != nil {
		ctx.discarded += 1
		return true
	}
	if ctx.sink != nil {
		ctx.sink(ctx.user_data, public)
	}
	return true
}
