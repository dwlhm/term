package feature_session_core

// The single input encoder (D7, SS41): every client's semantic input and every
// automation act become program bytes here, for the modes the session's
// program asked for, sanitized before they reach the PTY.

import ss "../../../packages/state_sync"
import terminal "../../core/terminal"

// core_encode_input appends in's bytes for t's program to out. .Unsupported
// when the program did not ask for it (a mouse report without tracking, a
// focus report without ?1004); out is then unchanged.
core_encode_input :: proc(t: ^terminal.Terminal, input: ss.Input, out: ^[dynamic]u8) -> ss.Error {
	return .Not_Implemented
}
