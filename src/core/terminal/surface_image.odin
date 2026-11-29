package core_terminal

import "core:fmt"
import extension "extension"
import parser "parser"

// terminal_surface_bind_image shows Kitty image `image_id` in surface `id`
// instead of its grid (OSC 8400;10), or the grid again for image 0. The id is
// pinned while bound, so the image may arrive after the bind and frames for
// it replace it in place.
terminal_surface_bind_image :: proc(t: ^Terminal, id: u16, image_id: u32, fit: extension.Surface_Fit) -> bool {
	s := terminal_surface_find(t, id)
	if s == nil do return false
	if image_id != s.image_id {
		if image_id != 0 && !extension.kitty_pin(terminal_kitty_state(t), image_id) do return false
		_surface_unbind_image(t, s)
		s.image_id = image_id
	}
	s.fit = fit
	t.surfaces_dirty = true
	return true
}

_surface_unbind_image :: proc(t: ^Terminal, s: ^Terminal_Surface) {
	if s.image_id == 0 do return
	extension.kitty_unpin(terminal_kitty_state(t), s.image_id)
	s.image_id = 0
	t.surfaces_dirty = true
}

// _surface_frame_fence answers OSC 8400;13;<id>;<seq> with the same sequence
// once every frame the app sent before it is committed, so the app knows when
// it may reuse the buffer it sent them from. Frames commit in stream order.
_surface_frame_fence :: proc(t: ^Terminal, id: u16, seq: u32) -> bool {
	if terminal_surface_find(t, id) == nil do return false
	buf: [48]u8
	reply := fmt.bprintf(buf[:], "\x1b]8400;13;%d;%d\x1b\\", id, seq)
	return parser.parser_emit_response(&t.parser, transmute([]u8)reply)
}
