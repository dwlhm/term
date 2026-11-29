package feature_session_proto

import "core:unicode/utf8"

ROW_COMMAND_MAX :: 256

// sanitize_command copies src to dst up to ROW_COMMAND_MAX bytes, stripping C0/C1
// control characters (including DEL and 0x80..0x9F) and invalid UTF-8 bytes,
// never truncating in the middle of a multi-byte UTF-8 code point.
sanitize_command :: proc(dst: []u8, src: string) -> int {
	out := 0
	limit := min(len(dst), ROW_COMMAND_MAX)
	for i := 0; i < len(src); {
		r, size := utf8.decode_rune_in_string(src[i:])
		if size <= 0 do break
		if r == utf8.RUNE_ERROR && size == 1 {
			i += 1
			continue
		}
		if r < 0x20 || r == 0x7f || (r >= 0x80 && r <= 0x9f) {
			i += size
			continue
		}
		if out + size > limit do break
		copy(dst[out:out + size], src[i:i + size])
		out += size
		i += size
	}
	return out
}
