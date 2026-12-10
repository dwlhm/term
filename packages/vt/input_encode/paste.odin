package input_encode

// Pasted text -> the bytes a program receives. With bracketed paste (?2004)
// every start/end marker inside the text is removed, so clipboard text cannot
// end the paste early and run the rest as typed commands; removal can make a
// new marker out of the bytes around it, so it repeats until none is left.
// Line ends become CR, as typing Enter (and xterm's paste) would send.

PASTE_START :: "\x1b[200~"
PASTE_END   :: "\x1b[201~"

// encode_paste appends text for a program to out, wrapped in the paste markers
// when bracketed. It allocates nothing beyond out's growth.
encode_paste :: proc(text: string, bracketed: bool, out: ^[dynamic]u8) {
	if !bracketed {
		_append_lines(out, text)
		return
	}
	append(out, PASTE_START)
	start := len(out)
	_append_lines(out, text)
	for _strip_markers(out, start) {}
	append(out, PASTE_END)
}

// _strip_markers removes every marker in out[start:] in one left-to-right pass,
// in place; true = it removed one.
@(private = "file")
_strip_markers :: proc(out: ^[dynamic]u8, start: int) -> bool {
	w, removed := start, false
	for r := start; r < len(out); {
		if _marker_at(out[:], r) {
			r += len(PASTE_START)
			removed = true
			continue
		}
		out[w] = out[r]
		w, r = w + 1, r + 1
	}
	resize(out, w)
	return removed
}

@(private = "file")
_marker_at :: proc(b: []u8, i: int) -> bool {
	if i + len(PASTE_START) > len(b) do return false
	s := string(b[i:][:len(PASTE_START)])
	return s == PASTE_START || s == PASTE_END
}

// _append_lines appends text with every CRLF or LF turned into CR.
@(private = "file")
_append_lines :: proc(out: ^[dynamic]u8, text: string) {
	for i := 0; i < len(text); i += 1 {
		switch {
		case text[i] == '\r' && i + 1 < len(text) && text[i + 1] == '\n':
			append(out, '\r')
			i += 1
		case text[i] == '\n':
			append(out, '\r')
		case:
			append(out, text[i])
		}
	}
}
