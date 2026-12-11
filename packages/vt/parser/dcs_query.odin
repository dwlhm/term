package terminal_parser

// DCS queries a program sends to learn about the terminal (xterm ctlseqs):
//   XTGETTCAP  DCS + q Pt ST   Pt: hex-encoded terminfo/termcap names, ';'-separated
//   DECRQSS    DCS $ q Pt ST   Pt: the final (and intermediates) of a setting
// Answers are built in a fixed buffer and queued whole or not at all: a cut
// DCS would swallow the program's next input until some later ST.

import "core:strconv"
import cell "../cell"

// TERMCAP_TERM_NAME is the TERM Term advertises (src/features/holder/holder_env.odin
// TERM_ENV); XTGETTCAP TN/name answers it, as xterm answers its term_name.
TERMCAP_TERM_NAME :: "xterm-256color"

// Termcap_Entry is one capability XTGETTCAP answers. Values are the bytes the
// terminfo entry holds (ESC as 0x1b, not "\E"); boolean = no "=value".
Termcap_Entry :: struct {
	name:    string,
	value:   string,
	boolean: bool,
}

// TERMCAP_ENTRIES: only what Term implements. tests/conformance/
// device_query_test.odin feeds each string and checks its effect.
@(rodata)
TERMCAP_ENTRIES := [?]Termcap_Entry{
	{name = "TN", value = TERMCAP_TERM_NAME},
	{name = "name", value = TERMCAP_TERM_NAME},
	{name = "Co", value = "256"},
	{name = "colors", value = "256"},
	// xterm answers its per-channel width when all three are equal.
	{name = "RGB", value = "8"},
	{name = "Tc", boolean = true},
	{name = "setrgbf", value = "\x1b[38;2;%p1%d;%p2%d;%p3%dm"},
	{name = "setrgbb", value = "\x1b[48;2;%p1%d;%p2%d;%p3%dm"},
	{name = "Ms", value = "\x1b]52;%p1%s;%p2%s\x07"},
	{name = "Ss", value = "\x1b[%p1%d q"},
	{name = "Se", value = "\x1b[0 q"},
	{name = "Smulx", value = "\x1b[4:%p1%dm"},
	{name = "Setulc", value = "\x1b[58:2::%p1%{65536}%/%d:%p1%{256}%/%{255}%&%d:%p1%{255}%&%d%;m"},
	{name = "Sync", value = "\x1b[?2026%?%p1%{1}%-%tl%eh%;"},
	{name = "indn", value = "\x1b[%p1%dS"},
}

// XTGETTCAP_MAX_NAME: the longest name, in decoded bytes, looked up; a longer
// one cannot be a capability and is answered without being echoed.
XTGETTCAP_MAX_NAME :: 32

// Dcs_Reply is an answer under construction; overflow = it did not fit.
@(private)
Dcs_Reply :: struct {
	buf:      [256]u8,
	n:        int,
	overflow: bool,
}

@(private)
_reply_str :: proc(r: ^Dcs_Reply, s: string) {
	if r.n + len(s) > len(r.buf) {
		r.overflow = true
		return
	}
	copy(r.buf[r.n:], s)
	r.n += len(s)
}

@(private)
_reply_bytes :: proc(r: ^Dcs_Reply, b: []u8) { _reply_str(r, string(b)) }

@(private)
_reply_int :: proc(r: ^Dcs_Reply, v: int) {
	tmp: [24]u8
	_reply_str(r, strconv.write_int(tmp[:], i64(v), 10))
}

@(private)
_reply_hex :: proc(r: ^Dcs_Reply, s: string) {
	DIGITS := "0123456789ABCDEF"
	for i in 0..<len(s) {
		pair := [2]u8{DIGITS[s[i] >> 4], DIGITS[s[i] & 0xF]}
		_reply_bytes(r, pair[:])
	}
}

// _reply_emit queues the reply only if all of it fits in the response buffer.
@(private)
_reply_emit :: proc(p: ^Parser, r: ^Dcs_Reply) -> bool {
	if r.overflow || r.n > len(p.response_buf) - p.response_len do return false
	return parser_emit_response(p, r.buf[:r.n])
}

// _parser_dcs_query answers XTGETTCAP and DECRQSS; false = the DCS is neither.
_parser_dcs_query :: proc(p: ^Parser, payload: []u8) -> bool {
	if len(payload) < 2 || payload[1] != 'q' do return false
	switch payload[0] {
	case '+':
		_parser_xtgettcap(p, payload[2:])
		return true
	case '$':
		_parser_decrqss(p, string(payload[2:]))
		return true
	}
	return false
}

// _parser_xtgettcap answers each name with its own DCS, in order: 1 + r
// name[=value] when Term has it, 0 + r name when not, 0 + r alone when the
// name is not hex. xterm instead combines the answers in one DCS and stops at
// the first unknown name (ctlseqs XTGETTCAP); one DCS per name, as kitty
// answers, never makes an unknown name look like a boolean, and a client of
// one name (fish asks indn) gets the same bytes either way. Neovim's
// vim.tty.query reads both forms.
_parser_xtgettcap :: proc(p: ^Parser, list: []u8) {
	rest := list
	for {
		end := len(rest)
		for i in 0..<len(rest) do if rest[i] == ';' { end = i; break }
		if !_parser_xtgettcap_one(p, rest[:end]) do return // the buffer is full: later answers would not fit either
		if end == len(rest) do return
		rest = rest[end + 1:]
	}
}

@(private)
_hex_digit :: proc(b: u8) -> (v: u8, ok: bool) {
	switch b {
	case '0'..='9': return b - '0', true
	case 'a'..='f': return b - 'a' + 10, true
	case 'A'..='F': return b - 'A' + 10, true
	}
	return 0, false
}

@(private)
_parser_xtgettcap_one :: proc(p: ^Parser, hex: []u8) -> bool {
	r: Dcs_Reply
	name_buf: [XTGETTCAP_MAX_NAME]u8
	valid := len(hex) > 0 && len(hex) % 2 == 0 && len(hex) / 2 <= XTGETTCAP_MAX_NAME
	for i := 0; valid && i < len(hex); i += 2 {
		hi, ok1 := _hex_digit(hex[i])
		lo, ok2 := _hex_digit(hex[i + 1])
		valid = ok1 && ok2
		name_buf[i / 2] = hi << 4 | lo
	}
	if !valid {
		_reply_str(&r, "\x1bP0+r\x1b\\")
		return _reply_emit(p, &r)
	}
	name := string(name_buf[:len(hex) / 2])
	for e in TERMCAP_ENTRIES {
		if e.name != name do continue
		_reply_str(&r, "\x1bP1+r")
		_reply_bytes(&r, hex)
		if !e.boolean {
			_reply_str(&r, "=")
			_reply_hex(&r, e.value)
		}
		_reply_str(&r, "\x1b\\")
		return _reply_emit(p, &r)
	}
	_reply_str(&r, "\x1bP0+r")
	_reply_bytes(&r, hex)
	_reply_str(&r, "\x1b\\")
	return _reply_emit(p, &r)
}

// _parser_decrqss answers DCS 1 $ r <setting> ST with the control function
// that restores the setting, or DCS 0 $ r ST for one Term does not have
// (ctlseqs DECRQSS; esctest escutil.ReadSelectionOrSetting).
_parser_decrqss :: proc(p: ^Parser, setting: string) {
	r: Dcs_Reply
	_reply_str(&r, "\x1bP1$r")
	switch setting {
	case "m": // SGR
		_decrqss_sgr(p, &r)
	case " q": // DECSCUSR: 1/2 block, 3/4 underline, 5/6 bar; the odd one blinks
		code := 2
		#partial switch p.cursor.shape {
		case .Underline: code = 4
		case .Beam:      code = 6
		}
		if p.cursor.blinking do code -= 1
		_reply_int(&r, code)
	case "r": // DECSTBM
		_reply_int(&r, p.scroll_top + 1)
		_reply_str(&r, ";")
		_reply_int(&r, p.scroll_bottom + 1)
	case "s": // DECSLRM: the margins in effect (the whole line without DECLRMM)
		_reply_int(&r, _parser_eff_left(p) + 1)
		_reply_str(&r, ";")
		right := _parser_eff_right(p, p.active_grid) if p.active_grid != nil else p.scroll_right
		_reply_int(&r, right + 1)
	case:
		r = {}
		_reply_str(&r, "\x1bP0$r\x1b\\")
		_reply_emit(p, &r)
		return
	}
	_reply_str(&r, setting)
	_reply_str(&r, "\x1b\\")
	_reply_emit(p, &r)
}

// _decrqss_sgr writes the pen as SGR parameters from reset: "0", then each
// attribute in ascending order, then the colours. Direct and 256 colours use
// the ITU T.416 colon form (38:2::r:g:b, 38:5:n), the only form Neovim's
// truecolor probe accepts (it matches ^48:2:); Term's SGR reads it back.
@(private)
_decrqss_sgr :: proc(p: ^Parser, r: ^Dcs_Reply) {
	c := &p.cursor
	_reply_str(r, "0")
	if .Bold in c.active_style   do _reply_str(r, ";1")
	if .Dim in c.active_style    do _reply_str(r, ";2")
	if .Italic in c.active_style do _reply_str(r, ";3")
	if .Underline in c.active_style {
		switch c.underline_style {
		case .None, .Single: _reply_str(r, ";4")
		case .Double:        _reply_str(r, ";21")
		case .Curly, .Dotted, .Dashed:
			_reply_str(r, ";4:")
			_reply_int(r, int(c.underline_style))
		}
	}
	if .Blink in c.active_style  do _reply_str(r, ";5")
	if .Invert in c.active_style do _reply_str(r, ";7")
	if .Hidden in c.active_style do _reply_str(r, ";8")
	if .Strike in c.active_style do _reply_str(r, ";9")
	if c.direct_color.overline   do _reply_str(r, ";53")
	_decrqss_color(r, c.direct_color.has_fg, c.direct_color.fg, c.active_fg, .Fg_Explicit in c.active_flags, cell.CELL_DEFAULT.fg, 30, 90, "38")
	_decrqss_color(r, c.direct_color.has_bg, c.direct_color.bg, c.active_bg, .Bg_Explicit in c.active_flags, cell.CELL_DEFAULT.bg, 40, 100, "48")
	switch u := c.direct_color.underline; u.mode {
	case .Rgb:
		_decrqss_rgb(r, "58", u.rgb)
	case .Palette:
		_reply_str(r, ";58:5:")
		_reply_int(r, int(u.index))
	case .Default:
	}
}

@(private)
_decrqss_rgb :: proc(r: ^Dcs_Reply, ext: string, rgb: [3]u8) {
	_reply_str(r, ";")
	_reply_str(r, ext)
	_reply_str(r, ":2:")
	for v in rgb {
		_reply_str(r, ":")
		_reply_int(r, int(v))
	}
}

// _decrqss_color writes nothing for the default colour (SGR 0 sets it).
@(private)
_decrqss_color :: proc(r: ^Dcs_Reply, has_rgb: bool, rgb: [3]u8, idx: u8, explicit: bool, default_idx: u8, base, bright_base: int, ext: string) {
	switch {
	case has_rgb:
		_decrqss_rgb(r, ext, rgb)
	case idx == default_idx && !explicit:
	case idx < 8:
		_reply_str(r, ";")
		_reply_int(r, base + int(idx))
	case idx < 16:
		_reply_str(r, ";")
		_reply_int(r, bright_base + int(idx) - 8)
	case:
		_reply_str(r, ";")
		_reply_str(r, ext)
		_reply_str(r, ":5:")
		_reply_int(r, int(idx))
	}
}
