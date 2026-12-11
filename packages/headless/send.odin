package headless

// SEND and ACT: a client types into a session, like a person typing. What one
// request types goes to the program as one run appended to to_pty, after
// what is already there: two requests never interleave (law H2). A client
// other than the lease holder is refused (law H3).

Send_Error :: enum u8 {
	None,
	Exited, // the session's program has ended
	Busy,   // another client holds the session's lease
}

// send_check: why from may not type into s now, or .None.
send_check :: proc(s: ^Session, from: Client_Id) -> Send_Error {
	switch {
	case session_exited(s):     return .Exited
	case lease_blocks(s, from): return .Busy
	}
	return .None
}

// send appends bytes to to_pty when from may type into s, and marks the
// screen generation the input went in at.
send :: proc(s: ^Session, from: Client_Id, bytes: []u8, to_pty: ^[dynamic]u8) -> Send_Error {
	if err := send_check(s, from); err != .None do return err
	append(to_pty, ..bytes)
	s.input_gen = s.gen
	return .None
}
