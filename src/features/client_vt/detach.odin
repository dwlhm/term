package feature_client_vt

// The detach keys, as SSH has them: `~.` typed at the start of a line
// (after Enter, or first). `~~` there sends one `~`; a `~` followed by
// anything else sends both.

Detach :: enum u8 {
	Line_Start, // the next key starts a line
	Tilde,      // a `~` at the start of a line, held
	Mid,        // inside a line
}

// detach_filter passes typed bytes to keep, but for the detach keys;
// true = they were typed (nothing after them is kept).
detach_filter :: proc(d: ^Detach, typed: []u8, keep: ^[dynamic]u8) -> (detach: bool) {
	for b in typed {
		switch d^ {
		case .Tilde:
			switch b {
			case '.': return true
			case '~': append(keep, '~')
			case:     append(keep, '~', b)
			}
			d^ = .Line_Start if b == '\r' || b == '\n' else .Mid
		case .Line_Start, .Mid:
			if d^ == .Line_Start && b == '~' {
				d^ = .Tilde
				continue
			}
			append(keep, b)
			d^ = .Line_Start if b == '\r' || b == '\n' else .Mid
		}
	}
	return false
}
