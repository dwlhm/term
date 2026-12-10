package terminal_extension

import "base:runtime"

// Media_Loader: the engine's only way to bytes outside the stream (core spec,
// Media_Loader). A Kitty transfer by file (t=f), temporary file (t=t) or
// shared memory (t=s) asks it; the engine works out what to read and decodes
// the bytes, the loader opens, checks and reads them. With no loader every
// such transfer fails as an unreadable file does (EBADF).
Media_Loader :: struct {
	// load answers req with bytes owned by allocator, or ok = false for every
	// failure (the program is not told which check refused it).
	load: proc(user: rawptr, req: Media_Request, allocator: runtime.Allocator) -> (data: []u8, ok: bool),
	user: rawptr,
}

Media_Kind :: enum u8 {
	File,      // t=f: read, never removed
	Temp_File, // t=t: read, then removed when it really is a temporary file
	Shm,       // t=s: a POSIX shared memory object, read, then unlinked
}

Media_Request :: struct {
	kind:       Media_Kind,
	name:       string, // the path or object name, as the program sent it
	offset:     int,    // O=: where the data starts
	size:       int,    // bytes wanted from offset (fewer when the data ends sooner); 0 = all there is
	limit:      int,    // File/Temp_File: the most bytes read; Shm: the largest object taken
	session_id: u32,    // the Terminal's session (Terminal.session_id)
	bound:      bool,   // the image is bound to a surface: only this session's own objects
	discard:    bool,   // Shm: consume (unlink) the object but return no bytes
}

// media_load asks loader, or fails when there is none.
media_load :: proc(loader: ^Media_Loader, req: Media_Request, allocator: runtime.Allocator) -> (data: []u8, ok: bool) {
	if loader == nil || loader.load == nil do return nil, false
	return loader.load(loader.user, req, allocator)
}
