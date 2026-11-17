package core_terminal

// Input for an OSC 8400 surface reaches its program wrapped: OSC 8400;7;<id>;
// <hex bytes> ST, the way the program's surface protocol reads it.

import "core:fmt"

// SURFACE_INPUT_CHUNK: input bytes one OSC 8400;7 carries.
SURFACE_INPUT_CHUNK :: 256

@(private = "file")
_HEX := "0123456789abcdef"

// terminal_surface_input_append appends data for surface id to out, in
// SURFACE_INPUT_CHUNK pieces.
terminal_surface_input_append :: proc(out: ^[dynamic]u8, id: u16, data: []u8) {
	for at := 0; at < len(data); at += SURFACE_INPUT_CHUNK {
		head: [24]u8
		append(out, ..transmute([]u8)fmt.bprintf(head[:], "\x1b]8400;7;%d;", id))
		for b in data[at:min(at + SURFACE_INPUT_CHUNK, len(data))] do append(out, _HEX[b >> 4], _HEX[b & 0x0F])
		append(out, 0x1b, '\\')
	}
}
