package codec

// What a protocol on packages/ipc declares (IPC spec 7.3): its name, version,
// roles and message catalog. Plain data: ipc checks and enforces it when a
// server, client or link opens; a message package (session_wire) only
// describes it.

// Version is a wire version. Before 1.0 a peer must match major and minor;
// from 1.0 on, major only. Sent in HELLO as major<<16 | minor<<8 | patch.
Version :: struct {
	major, minor, patch: u8,
}

Protocol :: struct {
	name:       string,           // in errors and logs, e.g. "term session"
	version:    Version,
	roles:      bit_set[0 ..< 64], // roles (application u8s) a server lets in
	catalog:    []Msg_Spec,       // empty for a Link; required by Server and Client
	hello_kind: u8,               // 0 = 3
	fail_kind:  u8,               // 0 = 4
}

// Msg_Spec: one request kind on channel 0 and the only answers it may get.
Msg_Spec :: struct {
	request:  u8,
	answer:   u8,   // the one valid final answer kind
	progress: u8,   // kind of progress answers; 0 = none
	notice:   bool, // a server → all notice (req 0), not a request
}
