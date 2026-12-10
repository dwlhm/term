package decimal

// Strict decimal numbers for text that crosses a trust boundary (a PTY's
// escape sequences, the control socket, ids a client names). core:strconv's
// parse_uint/parse_int accept "_" and "+", detect a base from a prefix when
// none is given, and wrap an overflowing number round ("18446744073709551617"
// parses as 1, ok); here a number is ASCII digits only, with an optional "-"
// for a signed one, and one that does not fit is refused.

// parse_u64: s is one or more ASCII digits whose value fits a u64.
parse_u64 :: proc(s: string) -> (v: u64, ok: bool) {
	if len(s) == 0 do return 0, false
	for c in transmute([]u8)s {
		if c < '0' || c > '9' do return 0, false
		d := u64(c - '0')
		if v > (max(u64) - d) / 10 do return 0, false
		v = v * 10 + d
	}
	return v, true
}

// parse_u32: parse_u64 within a u32.
parse_u32 :: proc(s: string) -> (v: u32, ok: bool) {
	w := parse_u64(s) or_return
	if w > u64(max(u32)) do return 0, false
	return u32(w), true
}

// parse_i64: an optional "-" then parse_u64's digits, within an i64.
parse_i64 :: proc(s: string) -> (v: i64, ok: bool) {
	neg := len(s) > 0 && s[0] == '-'
	w := parse_u64(s[1:] if neg else s) or_return
	if neg {
		if w > u64(max(i64)) + 1 do return 0, false
		return -i64(w - 1) - 1, true
	}
	if w > u64(max(i64)) do return 0, false
	return i64(w), true
}

// parse_int: parse_i64 within an int.
parse_int :: proc(s: string) -> (v: int, ok: bool) {
	w := parse_i64(s) or_return
	if w < i64(min(int)) || w > i64(max(int)) do return 0, false
	return int(w), true
}
