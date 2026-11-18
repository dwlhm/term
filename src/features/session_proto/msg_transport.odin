package feature_session_proto

// The control channel between a transport (a term program running
// term.transport) and the adapter it runs: one socket, fd 3 of the adapter,
// framed like the session link ([kind u8][channel u32 = 0][len u32]
// [payload]; a frame with an fd is kind 255 = [kind][payload] + SCM_RIGHTS).
// term speaks first (TRANSPORT_HELLO). For each party that reaches it, the
// adapter sends OPEN with what that party claims; term answers CHANNEL with
// an fd (a session link past HELLO, narrowed to the party's grant, acting
// as its principal) or REFUSE. Unknown kinds are ignored.

TRANSPORT_VERSION :: u32(1)

TRANSPORT_HELLO   :: u8(16) // term → adapter, first: u32 control version · u32 session link version (major<<16|minor<<8|patch)
TRANSPORT_OPEN    :: u8(17) // adapter → term: u32 id · str claim
TRANSPORT_CHANNEL :: u8(18) // term → adapter, with the fd: u32 id · bool control · bool create
TRANSPORT_REFUSE  :: u8(19) // term → adapter: u32 id · str reason

TRANSPORT_CLAIM_MAX :: 4096 // bytes of a claim
TRANSPORT_OPENS_MAX :: 32   // OPENs waiting for an answer; past that one is refused at once
TRANSPORT_FRAME_MAX :: TRANSPORT_CLAIM_MAX + 64

Transport_Hello :: struct {
	version: u32,
	link:    u32,
}

Transport_Open :: struct {
	id:    u32,
	claim: string, // opaque to term: the transport's principal hook reads it
}

Transport_Channel :: struct {
	id:      u32,
	control: bool, // false = observe: the adapter need not take input
	create:  bool,
}

Transport_Refuse :: struct {
	id:     u32,
	reason: string,
}
