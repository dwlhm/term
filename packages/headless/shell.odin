package headless

// Shell integration marks: OSC 133 (semantic prompts with kitty's options)
// and VS Code's OSC 633. The parser applies the prompt marks to the screen
// (parser/osc133.odin); here the session keeps what the shell says about its
// command, and hands every mark to its hooks (the core's state machine and
// command blocks).
//   [KI] https://sw.kovidgoyal.net/kitty/shell-integration/ (cmdline, cmdline_url)
//   [VS] https://code.visualstudio.com/docs/terminal/shell-integration and
//        vscode src/vs/platform/terminal/common/xterm/shellIntegrationAddon.ts
//
// Everything here reads hostile program output: each value is decoded into a
// fixed buffer (no allocation), at most its size, and control characters and
// invalid UTF-8 never come out.

import "core:unicode/utf8"
import "core:strings"
import parser "../vt/parser"

// SHELL_COMMAND_MAX bounds the command line a shell reports, as the core's
// command block bounds the one it reads off the screen (Core_Block.cmd_buf).
SHELL_COMMAND_MAX :: 1024

// model_shell_command is the command line the shell reported for the
// command it is about to run or runs (133;C cmdline/cmdline_url, 633;E);
// "" when it reported none since its last prompt.
model_shell_command :: proc(sess: ^Terminal_Model) -> string {
	if sess == nil do return ""
	return string(sess.shell_cmd_buf[:sess.shell_cmd_len])
}

_osc_133_handler :: proc(user_data: rawptr, osc_id: int, payload: string, term_ptr: rawptr, _: string) -> bool {
	sess := (^Terminal_Model)(user_data)
	if sess == nil do return false
	m := parser.osc133_parse(payload)
	if m.cmd == 0 do return false
	_session_on_mark(sess, m, payload)
	return true
}

_osc_633_handler :: proc(user_data: rawptr, osc_id: int, payload: string, term_ptr: rawptr, _: string) -> bool {
	sess := (^Terminal_Model)(user_data)
	if sess == nil do return false
	if m, ok := parser.osc633_as_133(payload); ok {
		_session_on_mark(sess, m, payload)
		return true
	}
	// [VS] "OSC 633 ; E [; <CommandLine> [; <Nonce>]] ST" and
	// "OSC 633 ; P ; Cwd=<value> ; <nonce> ST": the value is one field; the
	// nonce after it is not read (see docs/PROTOCOL.md: Term sets no nonce, so
	// none can be verified, and the command line is only shown).
	rest := payload
	cmd, _ := strings.split_iterator(&rest, ";")
	arg, _ := strings.split_iterator(&rest, ";")
	switch cmd {
	case "E":
		n := _vscode_unescape(sess.shell_cmd_buf[:], arg)
		sess.shell_cmd_len = _clean_text(sess.shell_cmd_buf[:n])
	case "P":
		// [VS] the property is deserialized whole, then split at its first '='.
		buf: [SHELL_COMMAND_MAX]u8
		prop := string(buf[:_vscode_unescape(buf[:], arg)])
		eq := strings.index_byte(prop, '=')
		if eq < 0 || prop[:eq] != "Cwd" do return true // [VS] "only known properties will be handled"
		_set_cwd_path(sess, prop[eq + 1:])
	case:
		return false
	}
	return true
}

// _session_on_mark: one prompt mark, OSC 133 or 633 A-D.
@(private = "file")
_session_on_mark :: proc(sess: ^Terminal_Model, m: parser.Osc133, payload: string) {
	switch m.cmd {
	case 'A', 'N':
		// A primary prompt starts a new command: the last one's line is gone.
		if m.kind != .Secondary && m.kind != .Continuation do sess.shell_cmd_len = 0
		sess.in_prompt, sess.command_running = true, false
	case 'B', 'I':
		sess.in_prompt, sess.command_running = true, false
	case 'C':
		sess.in_prompt, sess.command_running = false, true
		sess.command_start_ms = sess.term.now_ms
		// [KI] "<OSC>133;C;cmdline=cmdline encoded by %q<ST> or
		// <OSC>133;C;cmdline_url=cmdline as UTF-8 URL %-escaped text<ST>".
		// As kitty/screen.c reads it (strstr(buf + 1, ";cmdline") == buf + 1),
		// it is C's first option and runs to the end: a ';' inside $'...' is
		// part of the command.
		if strings.has_prefix(m.options, "cmdline_url=") {
			url := m.options[len("cmdline_url="):]
			sess.shell_cmd_len = _clean_text(sess.shell_cmd_buf[:_url_unescape(sess.shell_cmd_buf[:], url)])
		} else if strings.has_prefix(m.options, "cmdline=") {
			line := m.options[len("cmdline="):]
			sess.shell_cmd_len = _clean_text(sess.shell_cmd_buf[:_shell_unquote(sess.shell_cmd_buf[:], line)])
		}
	case 'D':
		sess.in_prompt, sess.command_running = false, false
	}
	if sess.hooks.on_osc_133 != nil do sess.hooks.on_osc_133(sess.hooks.user, payload)
	if sess.state_sink.on_osc_133 != nil do sess.state_sink.on_osc_133(sess.state_sink.user, sess, payload)
	if m.cmd == 'D' do sess.shell_cmd_len = 0
}

// _set_cwd_path records an absolute path as OSC 7 would carry it
// (file:///<percent-encoded path>), so every reader of the cwd sees one form.
// A relative path, a NUL, or one that does not fit is ignored.
@(private = "file")
_set_cwd_path :: proc(sess: ^Terminal_Model, path: string) {
	if len(path) == 0 || path[0] != '/' do return
	hex := "0123456789ABCDEF"
	buf: [len(sess.cwd_buf)]u8 // the cwd changes only once the whole URL fits
	out := buf[:]
	n := copy(out, "file://")
	for i in 0 ..< len(path) {
		b := path[i]
		if b == 0 do return
		keep := (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || (b >= '0' && b <= '9') ||
			b == '/' || b == '.' || b == '_' || b == '~' || b == '-'
		need := 1 if keep else 3
		if n + need > len(out) do return
		if keep {
			out[n] = b
		} else {
			out[n], out[n + 1], out[n + 2] = '%', hex[b >> 4], hex[b & 15]
		}
		n += need
	}
	sess.cwd_len = copy(sess.cwd_buf[:], out[:n])
}

@(private = "file")
_hex_digit :: proc(c: u8) -> (u8, bool) {
	switch c {
	case '0' ..= '9': return c - '0', true
	case 'a' ..= 'f': return c - 'a' + 10, true
	case 'A' ..= 'F': return c - 'A' + 10, true
	}
	return 0, false
}

// _url_unescape: %XX is the byte XX; any other '%' stays as it is ([KI]
// "URL %-escaped text"; '+' is no space there).
_url_unescape :: proc(dst: []u8, src: string) -> int {
	n := 0
	for i := 0; i < len(src) && n < len(dst); n += 1 {
		dst[n] = src[i]
		i += 1
		if dst[n] == '%' && i + 1 < len(src) {
			hi, hi_ok := _hex_digit(src[i])
			lo, lo_ok := _hex_digit(src[i + 1])
			if hi_ok && lo_ok {
				dst[n] = hi << 4 | lo
				i += 2
			}
		}
	}
	return n
}

// _vscode_unescape follows vscode's deserializeVSCodeOscMessage: "\\" is a
// backslash and "\xAB" (hex, any case) the byte AB; any other backslash stays.
_vscode_unescape :: proc(dst: []u8, src: string) -> int {
	n := 0
	for i := 0; i < len(src) && n < len(dst); n += 1 {
		dst[n] = src[i]
		i += 1
		if dst[n] != '\\' || i >= len(src) do continue
		if src[i] == '\\' {
			i += 1
		} else if (src[i] == 'x' || src[i] == 'X') && i + 2 < len(src) {
			hi, hi_ok := _hex_digit(src[i + 1])
			lo, lo_ok := _hex_digit(src[i + 2])
			if hi_ok && lo_ok {
				dst[n] = hi << 4 | lo
				i += 3
			}
		}
	}
	return n
}

// _shell_unquote undoes the quoting of bash's printf %q ([KI] "shell escaping
// with the addition of using ANSI C quoting for control characters ($''
// quoting)"): backslash escapes, '...', "..." and $'...'.
_shell_unquote :: proc(dst: []u8, src: string) -> int {
	Quote :: enum u8 { None, Single, Double, Ansi }
	q := Quote.None
	n := 0
	put :: #force_inline proc(dst: []u8, n: ^int, b: u8) {
		if n^ < len(dst) {
			dst[n^] = b
			n^ += 1
		}
	}
	for i := 0; i < len(src) && n < len(dst); {
		c := src[i]
		i += 1
		switch q {
		case .None:
			switch {
			case c == '\\' && i < len(src):
				if src[i] != '\n' do put(dst, &n, src[i])
				i += 1
			case c == '\'':
				q = .Single
			case c == '"':
				q = .Double
			case c == '$' && i < len(src) && src[i] == '\'':
				q = .Ansi
				i += 1
			case:
				put(dst, &n, c)
			}
		case .Single:
			if c == '\'' do q = .None
			else do put(dst, &n, c)
		case .Double:
			switch {
			case c == '"':
				q = .None
			case c == '\\' && i < len(src) && (src[i] == '$' || src[i] == '`' || src[i] == '"' || src[i] == '\\' || src[i] == '\n'):
				if src[i] != '\n' do put(dst, &n, src[i])
				i += 1
			case:
				put(dst, &n, c)
			}
		case .Ansi:
			if c == '\'' {
				q = .None
			} else if c != '\\' || i >= len(src) {
				put(dst, &n, c)
			} else {
				i += _ansi_c_escape(src[i:], dst, &n)
			}
		}
	}
	return n
}

// _ansi_c_escape decodes one escape of bash's $'...' (the text after the
// backslash) and returns how many bytes it used.
@(private = "file")
_ansi_c_escape :: proc(s: string, dst: []u8, n: ^int) -> int {
	put :: #force_inline proc(dst: []u8, n: ^int, b: u8) {
		if n^ < len(dst) {
			dst[n^] = b
			n^ += 1
		}
	}
	switch s[0] {
	case 'a': put(dst, n, 0x07)
	case 'b': put(dst, n, 0x08)
	case 'e', 'E': put(dst, n, 0x1b)
	case 'f': put(dst, n, 0x0c)
	case 'n': put(dst, n, '\n')
	case 'r': put(dst, n, '\r')
	case 't': put(dst, n, '\t')
	case 'v': put(dst, n, 0x0b)
	case 'x':
		v, used := u8(0), 1
		for used < 3 && used < len(s) {
			h, ok := _hex_digit(s[used])
			if !ok do break
			v = v << 4 | h
			used += 1
		}
		if used == 1 {
			put(dst, n, '\\')
			put(dst, n, 'x')
		} else {
			put(dst, n, v)
		}
		return used
	case '0' ..= '7':
		v, used := u32(0), 0
		for used < 3 && used < len(s) && s[used] >= '0' && s[used] <= '7' {
			v = v * 8 + u32(s[used] - '0')
			used += 1
		}
		put(dst, n, u8(v & 0xff))
		return used
	case:
		put(dst, n, s[0]) // \\ \' \" \? and anything else: the character
	}
	return 1
}

// _clean_text keeps buf's valid UTF-8 in place and returns its new length: a
// tab or line break becomes a space, every other C0, DEL and C1 control and
// every invalid byte (a rune a bound cut in half among them) is dropped.
_clean_text :: proc(buf: []u8) -> int {
	n := 0
	for i := 0; i < len(buf); {
		r, size := utf8.decode_rune(buf[i:])
		if r == utf8.RUNE_ERROR && size <= 1 {
			i += 1
			continue
		}
		switch {
		case r == '\t' || r == '\n' || r == '\r':
			buf[n] = ' '
			n += 1
		case r < 0x20 || r == 0x7f || (r >= 0x80 && r <= 0x9f):
		case:
			copy(buf[n:], buf[i:i + size])
			n += size
		}
		i += size
	}
	return n
}
