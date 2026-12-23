#+build !darwin
#+build !linux
#+build !windows
package text_core

import "base:runtime"

@(private)
_os_font_default :: proc(class: System_Font_Class, path_buf: []u8) -> (Font_Match, bool) {
	return {}, false
}

@(private)
_os_font_by_name :: proc(name: string, path_buf: []u8) -> (Font_Match, bool) {
	return {}, false
}

@(private)
_os_font_cascade :: proc(class: System_Font_Class, max_count: int, allocator: runtime.Allocator) -> []Font_Match {
	return nil
}

@(private)
_os_font_for_codepoint :: proc(
	lib:        ^Library,
	cp:         rune,
	class:      System_Font_Class,
	want_color: bool,
	path_buf:   []u8,
) -> (Font_Match, bool) {
	return {}, false
}
