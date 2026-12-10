package terminal_parser

import damage "../damage"
import grid "../grid"

// UTF-8 decoding as the WHATWG Encoding Standard's UTF-8 decoder
// (https://encoding.spec.whatwg.org/#utf-8-decoder), which is Unicode's
// "maximal subpart" practice (Unicode 3.9, Table 3-8): every ill-formed
// subsequence becomes one U+FFFD and decoding resumes at the byte that broke
// it. The second byte's range depends on the lead byte, which rules out
// overlong forms, surrogates (U+D800-DFFF) and anything above U+10FFFF.
UTF8_REPLACEMENT :: rune(0xFFFD)

// _parser_feed_utf8 takes a byte >= 0x80 in the Ground state. Bytes < 0x80
// reach it only through _parser_utf8_interrupted.
_parser_feed_utf8 :: proc(p: ^Parser, g: ^grid.Grid, d: ^damage.Damage_Tracker, b: u8) {
	if p.utf8_state == 0 {
		switch b {
		case 0xC2..=0xDF: p.utf8_state = 1
		case 0xE0..=0xEF: p.utf8_state = 2
		case 0xF0..=0xF4: p.utf8_state = 3
		case: // a continuation byte, C0/C1 (always overlong) or F5..FF
			_parser_put_char(p, g, d, UTF8_REPLACEMENT)
			return
		}
		p.utf8_buf[0] = b
		p.utf8_len = 1
		return
	}

	lo, hi := u8(0x80), u8(0xBF)
	if p.utf8_len == 1 {
		switch p.utf8_buf[0] {
		case 0xE0: lo = 0xA0 // below: overlong
		case 0xED: hi = 0x9F // above: a surrogate
		case 0xF0: lo = 0x90 // below: overlong
		case 0xF4: hi = 0x8F // above: past U+10FFFF
		}
	}
	if b < lo || b > hi {
		// The bytes so far are one maximal subpart; b starts afresh.
		p.utf8_state = 0
		p.utf8_len = 0
		_parser_put_char(p, g, d, UTF8_REPLACEMENT)
		_parser_feed_utf8(p, g, d, b)
		return
	}

	p.utf8_buf[p.utf8_len] = b
	p.utf8_len += 1
	p.utf8_state -= 1
	if p.utf8_state != 0 do return

	val: u32
	switch p.utf8_len {
	case 2:
		val = (u32(p.utf8_buf[0] & 0x1F) << 6) | u32(p.utf8_buf[1] & 0x3F)
	case 3:
		val = (u32(p.utf8_buf[0] & 0x0F) << 12) | (u32(p.utf8_buf[1] & 0x3F) << 6) | u32(p.utf8_buf[2] & 0x3F)
	case 4:
		val = (u32(p.utf8_buf[0] & 0x07) << 18) | (u32(p.utf8_buf[1] & 0x3F) << 12) | (u32(p.utf8_buf[2] & 0x3F) << 6) | u32(p.utf8_buf[3] & 0x3F)
	}
	p.utf8_len = 0
	_parser_put_char(p, g, d, rune(val))
}

// _parser_utf8_interrupted ends a sequence cut short by a byte below 0x80
// (text, a control, ESC, CAN/SUB): what was received is one U+FFFD.
_parser_utf8_interrupted :: proc(p: ^Parser, g: ^grid.Grid, d: ^damage.Damage_Tracker) {
	if p.utf8_state == 0 do return
	p.utf8_state = 0
	p.utf8_len = 0
	_parser_put_char(p, g, d, UTF8_REPLACEMENT)
}
