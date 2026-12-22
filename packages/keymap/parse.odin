package keymap

import "core:unicode/utf8"

// chord_parse parses a whitespace-separated sequence of up to MAX_SEQ chords
// (e.g. "ctrl+k ctrl+s" or "primary+s"). Platform is required because "primary"
// resolves to Super on Mac and Ctrl on Windows and Linux. Performs no heap allocations.
chord_parse :: proc(text: string, platform: Platform) -> (seq: Sequence, err: Parse_Error) {
	i := 0
	n := len(text)
	count := 0

	for i < n {
		for i < n && is_space(text[i]) do i += 1
		if i >= n do break
		start := i
		for i < n && !is_space(text[i]) do i += 1
		token := text[start:i]

		if count >= MAX_SEQ {
			count += 1
			continue
		}

		chord, cerr := parse_single_chord(token, platform, count)
		if cerr.kind != .None {
			return {}, cerr
		}
		seq.chords[count] = chord
		count += 1
	}

	if count == 0 {
		return {}, Parse_Error{kind = .Empty, token = text}
	}
	if count > MAX_SEQ {
		return {}, Parse_Error{kind = .Too_Long, token = text, chord_index = MAX_SEQ, chord_count = count}
	}
	seq.len = u8(count)
	return seq, {}
}

@(private = "file")
is_space :: proc "contextless" (b: u8) -> bool {
	return b == ' ' || b == '\t' || b == '\n' || b == '\r'
}

@(private = "file")
parse_single_chord :: proc(token: string, platform: Platform, chord_idx: int) -> (chord: Chord, err: Parse_Error) {
	if len(token) == 0 {
		return {}, Parse_Error{kind = .Empty, token = token, chord_index = chord_idx}
	}

	// Handle literal "+" key (alone or after trailing "+" such as "ctrl++").
	parts_end := len(token)
	key_token := ""
	has_explicit_plus_key := false
	if token == "+" {
		return Chord{key = K_PLUS, mods = {}}, {}
	}
	if len(token) >= 2 && token[len(token) - 1] == '+' && token[len(token) - 2] == '+' {
		key_token = "+"
		parts_end = len(token) - 2
		has_explicit_plus_key = true
	} else if token[len(token) - 1] == '+' {
		return {}, Parse_Error{kind = .Missing_Key, token = token, chord_index = chord_idx}
	}

	mods: Mods
	pos := 0
	for pos < parts_end {
		next_plus := -1
		for j in pos ..< parts_end {
			if token[j] == '+' {
				next_plus = j
				break
			}
		}

		if next_plus < 0 && !has_explicit_plus_key {
			// Last segment is the key.
			key_token = token[pos:parts_end]
			break
		}

		seg_end := next_plus if next_plus >= 0 else parts_end
		seg := token[pos:seg_end]
		if len(seg) == 0 {
			return {}, Parse_Error{kind = .Unknown_Modifier, token = seg, chord_index = chord_idx}
		}

		m, ok := parse_modifier(seg, platform)
		if !ok {
			return {}, Parse_Error{kind = .Unknown_Modifier, token = seg, chord_index = chord_idx}
		}
		if m in mods {
			return {}, Parse_Error{kind = .Duplicate_Modifier, token = seg, chord_index = chord_idx}
		}
		mods += {m}

		if next_plus < 0 do break
		pos = next_plus + 1
	}

	if len(key_token) == 0 {
		return {}, Parse_Error{kind = .Missing_Key, token = token, chord_index = chord_idx}
	}

	if _, is_mod := parse_modifier(key_token, platform); is_mod {
		return {}, Parse_Error{kind = .Modifier_As_Key, token = key_token, chord_index = chord_idx}
	}

	key, ok := parse_key_name(key_token)
	if !ok {
		return {}, Parse_Error{kind = .Unknown_Key, token = key_token, chord_index = chord_idx}
	}
	if key_is_modifier(key) {
		return {}, Parse_Error{kind = .Modifier_As_Key, token = key_token, chord_index = chord_idx}
	}

	return Chord{key = key, mods = mods}, {}
}

@(private = "file")
parse_modifier :: proc "contextless" (s: string, platform: Platform) -> (Mod, bool) {
	if eq_ci(s, "shift") do return .Shift, true
	if eq_ci(s, "ctrl") || eq_ci(s, "control") do return .Ctrl, true
	if eq_ci(s, "alt") || eq_ci(s, "opt") || eq_ci(s, "option") do return .Alt, true
	if eq_ci(s, "super") || eq_ci(s, "cmd") || eq_ci(s, "command") || eq_ci(s, "meta") || eq_ci(s, "win") || eq_ci(s, "gui") {
		return .Super, true
	}
	if eq_ci(s, "primary") {
		if platform == .Mac do return .Super, true
		return .Ctrl, true
	}
	return .Shift, false
}

@(private = "file")
parse_key_name :: proc "contextless" (s: string) -> (Key, bool) {
	if len(s) == 0 do return K_UNKNOWN, false

	// Single ASCII byte.
	if len(s) == 1 {
		b := s[0]
		if b >= 'A' && b <= 'Z' do return Key(b + ('a' - 'A')), true
		if b >= 0x21 && b <= 0x7e do return Key(b), true
		return K_UNKNOWN, false
	}

	// Named keys (ASCII, case-insensitive).
	if eq_ci(s, "tab") do return K_TAB, true
	if eq_ci(s, "enter") || eq_ci(s, "return") do return K_RETURN, true
	if eq_ci(s, "esc") || eq_ci(s, "escape") do return K_ESCAPE, true
	if eq_ci(s, "backspace") || eq_ci(s, "bs") do return K_BACKSPACE, true
	if eq_ci(s, "delete") || eq_ci(s, "del") do return K_DELETE, true
	if eq_ci(s, "space") do return K_SPACE, true

	if eq_ci(s, "up") do return K_UP, true
	if eq_ci(s, "down") do return K_DOWN, true
	if eq_ci(s, "left") do return K_LEFT, true
	if eq_ci(s, "right") do return K_RIGHT, true
	if eq_ci(s, "home") do return K_HOME, true
	if eq_ci(s, "end") do return K_END, true
	if eq_ci(s, "pageup") || eq_ci(s, "page_up") || eq_ci(s, "pgup") do return K_PAGEUP, true
	if eq_ci(s, "pagedown") || eq_ci(s, "page_down") || eq_ci(s, "pgdn") do return K_PAGEDOWN, true
	if eq_ci(s, "insert") || eq_ci(s, "ins") do return K_INSERT, true

	if eq_ci(s, "printscreen") || eq_ci(s, "print_screen") || eq_ci(s, "prtsc") do return K_PRINTSCREEN, true
	if eq_ci(s, "pause") do return K_PAUSE, true
	if eq_ci(s, "menu") do return K_MENU, true
	if eq_ci(s, "application") do return K_APPLICATION, true

	// Punctuation aliases.
	if eq_ci(s, "plus") do return K_PLUS, true
	if eq_ci(s, "minus") || eq_ci(s, "hyphen") do return K_MINUS, true
	if eq_ci(s, "equals") || eq_ci(s, "equal") do return K_EQUALS, true
	if eq_ci(s, "grave") || eq_ci(s, "backtick") do return K_GRAVE, true
	if eq_ci(s, "comma") do return K_COMMA, true
	if eq_ci(s, "period") do return K_PERIOD, true
	if eq_ci(s, "slash") do return K_SLASH, true
	if eq_ci(s, "backslash") do return K_BACKSLASH, true
	if eq_ci(s, "semicolon") do return K_SEMICOLON, true
	if eq_ci(s, "apostrophe") || eq_ci(s, "quote") do return K_APOSTROPHE, true
	if eq_ci(s, "leftbracket") || eq_ci(s, "lbracket") do return K_LEFTBRACKET, true
	if eq_ci(s, "rightbracket") || eq_ci(s, "rbracket") do return K_RIGHTBRACKET, true

	// Function keys F1..F24.
	if (s[0] == 'f' || s[0] == 'F') && len(s) >= 2 && len(s) <= 3 {
		num, ok := parse_small_uint(s[1:])
		if ok && num >= 1 && num <= 12 {
			return Key(u32(K_F1) + u32(num - 1)), true
		}
		if ok && num >= 13 && num <= 24 {
			return Key(u32(K_F13) + u32(num - 13)), true
		}
	}

	// Keypad keys.
	if eq_ci(s, "kp_0") do return K_KP_0, true
	if eq_ci(s, "kp_1") do return K_KP_1, true
	if eq_ci(s, "kp_2") do return K_KP_2, true
	if eq_ci(s, "kp_3") do return K_KP_3, true
	if eq_ci(s, "kp_4") do return K_KP_4, true
	if eq_ci(s, "kp_5") do return K_KP_5, true
	if eq_ci(s, "kp_6") do return K_KP_6, true
	if eq_ci(s, "kp_7") do return K_KP_7, true
	if eq_ci(s, "kp_8") do return K_KP_8, true
	if eq_ci(s, "kp_9") do return K_KP_9, true
	if eq_ci(s, "kp_enter") do return K_KP_ENTER, true
	if eq_ci(s, "kp_plus") do return K_KP_PLUS, true
	if eq_ci(s, "kp_minus") do return K_KP_MINUS, true
	if eq_ci(s, "kp_multiply") do return K_KP_MULTIPLY, true
	if eq_ci(s, "kp_divide") do return K_KP_DIVIDE, true
	if eq_ci(s, "kp_period") do return K_KP_PERIOD, true
	if eq_ci(s, "kp_equals") do return K_KP_EQUALS, true

	// Single multi-byte UTF-8 graphic rune.
	r, sz := utf8.decode_rune_in_string(s)
	if sz == len(s) && r != utf8.RUNE_ERROR && u32(r) >= 0x80 {
		return Key(r), true
	}

	return K_UNKNOWN, false
}

@(private = "file")
parse_small_uint :: proc "contextless" (s: string) -> (int, bool) {
	if len(s) == 0 do return 0, false
	v := 0
	for i in 0 ..< len(s) {
		c := s[i]
		if c < '0' || c > '9' do return 0, false
		v = v * 10 + int(c - '0')
	}
	return v, true
}

@(private = "file")
eq_ci :: proc "contextless" (a, b: string) -> bool {
	if len(a) != len(b) do return false
	for i in 0 ..< len(a) {
		ca := a[i]
		cb := b[i]
		if ca >= 'A' && ca <= 'Z' do ca += 'a' - 'A'
		if cb >= 'A' && cb <= 'Z' do cb += 'a' - 'A'
		if ca != cb do return false
	}
	return true
}

// sequence_format formats seq for menus, palettes, and diagnostics into buf
// without allocating. Modifier order follows platform guidelines:
//   - Mac:     ⌃⌥⇧⌘ (Apple HIG: Control, Option, Shift, Command)
//   - Windows: Ctrl+Shift+Alt+Win+ (Windows UX guide)
//   - Linux:   Shift+Ctrl+Alt+Super+ (GNOME HIG)
sequence_format :: proc(seq: Sequence, platform: Platform, buf: []u8) -> string {
	n := 0
	count := min(int(seq.len), MAX_SEQ)
	for i in 0 ..< count {
		if i > 0 do n = buf_append(buf, n, " ")
		n = format_chord_into(seq.chords[i], platform, buf, n)
	}
	return string(buf[:n])
}

@(private)
chord_format :: proc(c: Chord, platform: Platform, buf: []u8) -> string {
	n := format_chord_into(c, platform, buf, 0)
	return string(buf[:n])
}

@(private = "file")
format_chord_into :: proc(c: Chord, platform: Platform, buf: []u8, pos: int) -> int {
	n := pos
	switch platform {
	case .Mac:
		if .Ctrl in c.mods do n = buf_append(buf, n, "⌃")
		if .Alt in c.mods do n = buf_append(buf, n, "⌥")
		if .Shift in c.mods do n = buf_append(buf, n, "⇧")
		if .Super in c.mods do n = buf_append(buf, n, "⌘")
	case .Windows:
		if .Ctrl in c.mods do n = buf_append(buf, n, "Ctrl+")
		if .Shift in c.mods do n = buf_append(buf, n, "Shift+")
		if .Alt in c.mods do n = buf_append(buf, n, "Alt+")
		if .Super in c.mods do n = buf_append(buf, n, "Win+")
	case .Linux:
		if .Shift in c.mods do n = buf_append(buf, n, "Shift+")
		if .Ctrl in c.mods do n = buf_append(buf, n, "Ctrl+")
		if .Alt in c.mods do n = buf_append(buf, n, "Alt+")
		if .Super in c.mods do n = buf_append(buf, n, "Super+")
	}
	return format_key_into(c.key, platform, buf, n)
}

@(private = "file")
format_key_into :: proc(k: Key, platform: Platform, buf: []u8, pos: int) -> int {
	n := pos
	switch k {
	case K_TAB:         return buf_append(buf, n, "⇥" if platform == .Mac else "Tab")
	case K_RETURN:      return buf_append(buf, n, "↩" if platform == .Mac else "Enter")
	case K_ESCAPE:      return buf_append(buf, n, "⎋" if platform == .Mac else "Esc")
	case K_BACKSPACE:   return buf_append(buf, n, "⌫" if platform == .Mac else "Backspace")
	case K_DELETE:      return buf_append(buf, n, "⌦" if platform == .Mac else "Delete")
	case K_SPACE:       return buf_append(buf, n, "Space")
	// Microsoft Style Guide (keys-keyboard-shortcuts, 2026-12-17):
	// "plus sign (+): Spell out plus sign when referring to a key."
	// On Windows and Linux, '+' is the modifier separator, so format K_PLUS as
	// "Plus" to avoid ambiguous "Ctrl++" / "Shift+Alt++"; on Mac there is no
	// '+' separator ("⌘+").
	case K_PLUS:        return buf_append(buf, n, "+" if platform == .Mac else "Plus")
	case K_LEFT:        return buf_append(buf, n, "←" if platform == .Mac else "Left")
	case K_RIGHT:       return buf_append(buf, n, "→" if platform == .Mac else "Right")
	case K_UP:          return buf_append(buf, n, "↑" if platform == .Mac else "Up")
	case K_DOWN:        return buf_append(buf, n, "↓" if platform == .Mac else "Down")
	case K_HOME:        return buf_append(buf, n, "Home")
	case K_END:         return buf_append(buf, n, "End")
	case K_PAGEUP:      return buf_append(buf, n, "PageUp")
	case K_PAGEDOWN:    return buf_append(buf, n, "PageDown")
	case K_INSERT:      return buf_append(buf, n, "Insert")
	case K_PRINTSCREEN: return buf_append(buf, n, "PrintScreen")
	case K_PAUSE:       return buf_append(buf, n, "Pause")
	case K_MENU:        return buf_append(buf, n, "Menu")
	case K_APPLICATION: return buf_append(buf, n, "Application")
	case K_KP_0:        return buf_append(buf, n, "KP_0")
	case K_KP_1:        return buf_append(buf, n, "KP_1")
	case K_KP_2:        return buf_append(buf, n, "KP_2")
	case K_KP_3:        return buf_append(buf, n, "KP_3")
	case K_KP_4:        return buf_append(buf, n, "KP_4")
	case K_KP_5:        return buf_append(buf, n, "KP_5")
	case K_KP_6:        return buf_append(buf, n, "KP_6")
	case K_KP_7:        return buf_append(buf, n, "KP_7")
	case K_KP_8:        return buf_append(buf, n, "KP_8")
	case K_KP_9:        return buf_append(buf, n, "KP_9")
	case K_KP_ENTER:    return buf_append(buf, n, "KP_Enter")
	case K_KP_PLUS:     return buf_append(buf, n, "KP_Plus")
	case K_KP_MINUS:    return buf_append(buf, n, "KP_Minus")
	case K_KP_MULTIPLY: return buf_append(buf, n, "KP_Multiply")
	case K_KP_DIVIDE:   return buf_append(buf, n, "KP_Divide")
	case K_KP_PERIOD:   return buf_append(buf, n, "KP_Period")
	case K_KP_EQUALS:   return buf_append(buf, n, "KP_Equals")
	}

	if u32(k) >= u32(K_F1) && u32(k) <= u32(K_F12) {
		num := int(u32(k) - u32(K_F1)) + 1
		n = buf_append(buf, n, "F")
		return buf_append_int(buf, n, num)
	}
	if u32(k) >= u32(K_F13) && u32(k) <= u32(K_F24) {
		num := int(u32(k) - u32(K_F13)) + 13
		n = buf_append(buf, n, "F")
		return buf_append_int(buf, n, num)
	}

	// Lowercase ASCII letters render uppercase in shortcut labels.
	if k >= K_A && k <= K_Z {
		ch := u8(k) - ('a' - 'A')
		if n < len(buf) {
			buf[n] = ch
			n += 1
		}
		return n
	}

	// Other printable ASCII.
	if u32(k) >= 0x21 && u32(k) <= 0x7e {
		if n < len(buf) {
			buf[n] = u8(k)
			n += 1
		}
		return n
	}

	// Non-ASCII graphic Unicode rune.
	if key_is_graphic(k) {
		enc, sz := utf8.encode_rune(rune(k))
		return buf_append(buf, n, string(enc[:sz]))
	}

	return buf_append(buf, n, "Unknown")
}

@(private)
buf_append :: proc "contextless" (buf: []u8, pos: int, s: string) -> int {
	if pos >= len(buf) do return len(buf)
	avail := len(buf) - pos
	n := min(len(s), avail)
	for i in 0 ..< n {
		buf[pos + i] = s[i]
	}
	return pos + n
}

@(private)
buf_append_int :: proc "contextless" (buf: []u8, pos: int, v: int) -> int {
	tmp: [24]u8
	x := v
	neg := false
	if x < 0 {
		neg = true
		x = -x
	}
	i := len(tmp)
	if x == 0 {
		i -= 1
		tmp[i] = '0'
	} else {
		for x > 0 {
			i -= 1
			tmp[i] = u8('0' + (x % 10))
			x /= 10
		}
	}
	if neg {
		i -= 1
		tmp[i] = '-'
	}
	return buf_append(buf, pos, string(tmp[i:]))
}
