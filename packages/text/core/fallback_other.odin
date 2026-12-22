#+build !darwin
#+build !linux
package text_core

// No OS fallback backend on this OS yet (DirectWrite is deferred until there
// is a Windows target): fallback_system reports .Unsupported.

@(private)
_os_fallback_init :: proc(lib: ^Library, entry: ^Face_Entry) -> Error {
	return .Unsupported
}

@(private)
_os_fallback_release :: proc(entry: ^Face_Entry) {}

@(private)
_os_query :: proc(lib: ^Library, entry: ^Face_Entry, grapheme: string, want_color: bool, path_buf: []u8) -> (path: string, index: int, found: bool) {
	return "", 0, false
}
