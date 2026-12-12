package headless

// SEND and ACT: a client types into a session, like a person typing. What one
// request types goes to the program as one To_Pty, after what is already
// queued: two requests never interleave (law H2). A client other than the
// lease holder is refused (law H3).

Send_Error :: enum u8 {
	None,
	Exited, // the session's program has ended
	Busy,   // another client holds the session's lease
}

// engine_set_input_room: how many bytes session id's program can be given
// now (nil = no bound). A request whose input does not fit is refused Busy,
// never queued to be lost on the way (the embedder knows its PTY path).
engine_set_input_room :: proc(e: ^Engine, id: u32, room: Maybe(int)) {
	if s := engine_session(e, id); s != nil do s.input_room = room
}

// input_fits: n bytes fit s's input room.
input_fits :: proc(s: ^Session, n: int) -> bool {
	room, bounded := s.input_room.?
	return !bounded || n <= room
}

// INPUT_NO_ROOM: why input that does not fit is refused.
INPUT_NO_ROOM :: "the program is not reading its input: %d bytes do not fit in the %d free"

// send_check: why from may not type into s now, or .None.
send_check :: proc(s: ^Session, from: Client_Id) -> Send_Error {
	switch {
	case session_exited(s):     return .Exited
	case lease_blocks(s, from): return .Busy
	}
	return .None
}
