package conformance

// What a program asks Term about itself through DCS: XTGETTCAP (capabilities)
// and DECRQSS (current settings).
//   xterm ctlseqs "DCS + q Pt ST" (XTGETTCAP) and "DCS $ q Pt ST" (DECRQSS)
//     — https://invisible-island.net/xterm/ctlseqs/ctlseqs.html
//   esctest2 tests/decrqss.py (DECRQSSTests) and escutil.ReadSelectionOrSetting
//   Clients: fish 4.2 asks XTGETTCAP indn and reads ESC P 1 + r … ST
//     (https://fishshell.com/docs/4.2/terminal-compatibility.html; src/input_common.rs
//     parse_dcs); Neovim asks Tc/RGB/setrgbf/setrgbb and Ms through
//     vim.tty.query, and DECRQSS m after SGR 48;2;1;2;3 for truecolor
//     (runtime/lua/vim/_core/defaults.lua, neovim#28776).
//
// A capability Term answers is something it implements: each XTGETTCAP case
// below also feeds the advertised string (with sample parameters) and checks
// its effect, so the answer cannot drift from the behaviour.

import "core:strings"
import "core:testing"
import terminal "../../src/core/terminal"
import cell "../../src/core/terminal/cell"
import session "../../src/features/session"

@(private = "file") dq_clip: string

@(private = "file")
dq_clip_sink :: proc(user: rawptr, text: string) -> bool {
	dq_clip = strings.clone(text, context.temp_allocator)
	return true
}

// hex: s as XTGETTCAP carries it, two upper-case hex digits per byte.
@(private = "file")
hex :: proc(s: string) -> string {
	digits := "0123456789ABCDEF"
	b := strings.builder_make(context.temp_allocator)
	for i in 0..<len(s) {
		strings.write_byte(&b, digits[s[i] >> 4])
		strings.write_byte(&b, digits[s[i] & 0xF])
	}
	return strings.to_string(b)
}

// tcap: the reply to one valid name; value "" is a boolean capability.
@(private = "file")
tcap :: proc(name, value: string, boolean := false) -> string {
	if boolean do return strings.concatenate({"\x1bP1+r", hex(name), "\x1b\\"}, context.temp_allocator)
	return strings.concatenate({"\x1bP1+r", hex(name), "=", hex(value), "\x1b\\"}, context.temp_allocator)
}

@(private = "file")
tq :: proc(names: ..string) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "\x1bP+q")
	for n, i in names {
		if i > 0 do strings.write_byte(&b, ';')
		strings.write_string(&b, hex(n))
	}
	strings.write_string(&b, "\x1b\\")
	return strings.to_string(b)
}

@(private = "file")
expect_cap :: proc(c: ^Ctx, name, value: string, boolean := false) -> bool {
	return expect_reply(c, tq(name), tcap(name, value, boolean))
}

@(private = "file")
dq_cell :: proc(c: ^Ctx, row, col: int) -> cell.Semantic_Cell { return terminal.terminal_get_cell(&c.sess.term, row, col) }

@(private = "file")
dq_dc :: proc(c: ^Ctx, row, col: int) -> cell.Direct_Color { return terminal.terminal_get_direct_color(&c.sess.term, row, col) }

// rqss: ask DECRQSS for `setting` and expect DCS 1 $ r <want><setting> ST.
@(private = "file")
rqss :: proc(c: ^Ctx, setting, want: string) -> bool {
	q := strings.concatenate({"\x1bP$q", setting, "\x1b\\"}, context.temp_allocator)
	return expect_reply(c, q, strings.concatenate({"\x1bP1$r", want, setting, "\x1b\\"}, context.temp_allocator))
}

// TERM Term advertises (src/platform/pty/pty_env.odin TERM_ENV): the name
// XTGETTCAP TN answers and whose terminfo the other answers extend.
@(private = "file")
TERM_NAME :: "xterm-256color"

@(private = "file") GAP_XTGETTCAP :: "XTGETTCAP is not implemented"
@(private = "file") GAP_DECRQSS :: "DECRQSS is not implemented"

XTGETTCAP_CASES := [?]Case{
	// Names: ctlseqs XTGETTCAP "TN for termcap name (or name for terminfo name)".
	{id = "xtgettcap.TN", spec = "DCS + q 544E ST answers DCS 1 + r 544E = hex(TERM) ST (ctlseqs XTGETTCAP: TN)", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		return expect_cap(c, "TN", TERM_NAME)
	}},
	{id = "xtgettcap.name", spec = "terminfo `name` answers as TN (ctlseqs XTGETTCAP)", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		return expect_cap(c, "name", TERM_NAME)
	}},
	{id = "xtgettcap.Co", spec = "Co answers the number of colours, 256 (ctlseqs XTGETTCAP: Co); SGR 38;5;255 works", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[38;5;255mX")
		return dq_cell(c, 0, 0).fg == 255 && expect_cap(c, "Co", "256")
	}},
	{id = "xtgettcap.colors", spec = "terminfo `colors` answers as Co (ctlseqs XTGETTCAP)", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		return expect_cap(c, "colors", "256")
	}},
	{id = "xtgettcap.RGB", spec = "RGB answers 8 bits per channel, as xterm with direct colour (ctlseqs XTGETTCAP: RGB); 38;2 works", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[38;2;1;2;3mX")
		return dq_dc(c, 0, 0).fg == {1, 2, 3} && expect_cap(c, "RGB", "8")
	}},
	{id = "xtgettcap.Tc", spec = "Tc (tmux truecolor flag) answers as a boolean: DCS 1 + r 5463 ST (Neovim termguicolors probe)", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		return expect_cap(c, "Tc", "", boolean = true)
	}},
	{id = "xtgettcap.setrgbf", spec = "setrgbf answers CSI 38;2;r;g;b m, which sets a direct foreground", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[38;2;9;8;7mX")
		return dq_dc(c, 0, 0).fg == {9, 8, 7} && expect_cap(c, "setrgbf", "\x1b[38;2;%p1%d;%p2%d;%p3%dm")
	}},
	{id = "xtgettcap.setrgbb", spec = "setrgbb answers CSI 48;2;r;g;b m, which sets a direct background", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[48;2;9;8;7mX")
		return dq_dc(c, 0, 0).bg == {9, 8, 7} && expect_cap(c, "setrgbb", "\x1b[48;2;%p1%d;%p2%d;%p3%dm")
	}},
	{id = "xtgettcap.Ms", spec = "Ms answers OSC 52 ; Pc ; Pd BEL, which writes the clipboard (Neovim osc52: the value must start with ESC ] 52)", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		dq_clip = ""
		session.session_set_clipboard_sink(c.sess, dq_clip_sink, nil)
		feed(c, "\x1b]52;c;aGk=\x07")
		return dq_clip == "hi" && expect_cap(c, "Ms", "\x1b]52;%p1%s;%p2%s\x07")
	}},
	{id = "xtgettcap.Ss", spec = "Ss answers DECSCUSR CSI Ps SP q, which sets the cursor shape", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[6 q")
		shape, blink, _ := terminal.terminal_cursor_style(&c.sess.term)
		return shape == .Beam && !blink && expect_cap(c, "Ss", "\x1b[%p1%d q")
	}},
	{id = "xtgettcap.Se", spec = "Se answers CSI 0 SP q, which returns to the power-on cursor (blinking block)", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[6 q\x1b[0 q")
		shape, blink, _ := terminal.terminal_cursor_style(&c.sess.term)
		return shape == .Block && blink && expect_cap(c, "Se", "\x1b[0 q")
	}},
	{id = "xtgettcap.Smulx", spec = "Smulx answers CSI 4:Ps m, which sets the underline shape", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[4:3mX")
		return dq_dc(c, 0, 0).underline_style == .Curly && expect_cap(c, "Smulx", "\x1b[4:%p1%dm")
	}},
	{id = "xtgettcap.Setulc", spec = "Setulc answers CSI 58:2::r:g:b m, which sets the underline colour", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[4;58:2::7:8:9mX")
		u := dq_dc(c, 0, 0).underline
		if u.mode != .Rgb || u.rgb != {7, 8, 9} { c.why = "CSI 58:2::7:8:9 m did not set the underline colour"; return false }
		return expect_cap(c, "Setulc", "\x1b[58:2::%p1%{65536}%/%d:%p1%{256}%/%{255}%&%d:%p1%{255}%&%d%;m")
	}},
	{id = "xtgettcap.Sync", spec = "Sync answers CSI ? 2026 h/l (p1 = 1 begins, 2 ends), which hold and release presentation", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?2026h")
		on := terminal.terminal_sync_output(&c.sess.term)
		feed(c, "\x1b[?2026l")
		return on && !terminal.terminal_sync_output(&c.sess.term) && expect_cap(c, "Sync", "\x1b[?2026%?%p1%{1}%-%tl%eh%;")
	}},
	{id = "xtgettcap.indn", spec = "indn answers SU CSI Ps S, which scrolls the content up (fish 4.2 scroll-content-up)", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		feed(c, "A\r\nB\r\nC\x1b[2S")
		if dq_cell(c, 0, 0).char != 'C' { c.why = "CSI 2 S did not scroll two lines up"; return false }
		return expect_cap(c, "indn", "\x1b[%p1%dS")
	}},
	// Form of the request and the reply.
	{id = "xtgettcap.unknown", spec = "an unknown name answers DCS 0 + r <name> ST (ctlseqs XTGETTCAP: invalid requests)", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1bP+q7a7a7a\x1b\\", "\x1bP0+r7a7a7a\x1b\\")
	}},
	{id = "xtgettcap.name-echoed-as-sent", spec = "the reply names the capability with the hex digits the request used (lower case stays lower case)", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1bP+q5463\x1b\\", "\x1bP1+r5463\x1b\\") && expect_reply(c, "\x1bP+q546e\x1b\\", "\x1bP0+r546e\x1b\\") &&
			strings.has_prefix(ask(c, "\x1bP+q544e\x1b\\"), "\x1bP1+r544e=")
	}},
	{id = "xtgettcap.case-sensitive", spec = "capability names are case-sensitive: tc is not Tc", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, tq("tc"), "\x1bP0+r" + "7463" + "\x1b\\")
	}},
	{id = "xtgettcap.several", spec = "names separated by ; are each answered, in order, one DCS per name", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		want := strings.concatenate({tcap("Tc", "", true), tcap("Co", "256"), tcap("indn", "\x1b[%p1%dS")}, context.temp_allocator)
		return expect_reply(c, tq("Tc", "Co", "indn"), want)
	}},
	{id = "xtgettcap.unknown-does-not-stop", spec = "an unknown name among several answers 0 for itself only; the names after it are answered", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		want := strings.concatenate({tcap("Tc", "", true), "\x1bP0+r7A7A\x1b\\", tcap("Co", "256")}, context.temp_allocator)
		return expect_reply(c, tq("Tc", "zz", "Co"), want)
	}},
	{id = "xtgettcap.invalid-hex", spec = "a name that is not hex (odd length, non-hex digit, control byte) answers DCS 0 + r ST without echoing it", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1bP+q546\x1b\\", "\x1bP0+r\x1b\\") &&
			expect_reply(c, "\x1bP+qzz\x1b\\", "\x1bP0+r\x1b\\") &&
			expect_reply(c, "\x1bP+q54\r63\x1b\\", "\x1bP0+r\x1b\\")
	}},
	{id = "xtgettcap.empty", spec = "an empty request, or an empty name between ;, answers DCS 0 + r ST", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1bP+q\x1b\\", "\x1bP0+r\x1b\\") &&
			expect_reply(c, "\x1bP+q5463;;5463\x1b\\", "\x1bP1+r5463\x1b\\\x1bP0+r\x1b\\\x1bP1+r5463\x1b\\")
	}},
	{id = "xtgettcap.long-name", spec = "a name longer than any capability answers DCS 0 + r ST, not an echo of it", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, strings.concatenate({"\x1bP+q", strings.repeat("41", 200, context.temp_allocator), "\x1b\\"}, context.temp_allocator), "\x1bP0+r\x1b\\")
	}},
	{id = "xtgettcap.flood-whole-replies", spec = "a request with more names than the answer buffer holds is answered with whole replies only, never a cut DCS", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		names := make([dynamic]string, context.temp_allocator)
		for _ in 0..<500 do append(&names, "Tc")
		r := ask(c, tq(..names[:]))
		n := strings.count(r, "\x1bP1+r5463\x1b\\")
		if n == 0 || len(r) != n * len("\x1bP1+r5463\x1b\\") { c.why = "a reply was cut or none was sent"; return false }
		return true
	}},
	{id = "xtgettcap.bel-terminated", spec = "a request ended by BEL is answered (with ST, as every DCS reply)", gap = GAP_XTGETTCAP, run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1bP+q5463\x07", "\x1bP1+r5463\x1b\\")
	}},
	// ECMA-48 8.3.94 PM / 8.3.128 SOS: their content is not a DCS.
	{id = "pm-sos.not-dcs", spec = "ESC ^ (PM) and ESC X (SOS) strings are ignored: a query inside them is not answered (ECMA-48 8.3.94, 8.3.128)", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b^+q5463\x1b\\", "") && expect_reply(c, "\x1bX$qm\x1b\\", "")
	}},
	{id = "pm-sos.no-sixel", spec = "a sixel stream inside SOS draws nothing (ECMA-48 8.3.128: SOS content is not interpreted)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1bXq#0;2;100;0;0#0~\x1b\\\x1b^q#0;2;100;0;0#0~\x1b\\")
		for img in kitty(c).images do if img.id != 0 { c.why = "an image was created"; return false }
		return true
	}},
}

DECRQSS_CASES := [?]Case{
	// SGR: ctlseqs DECRQSS "m ⇒ SGR"; esctest test_DECRQSS_SGR.
	{id = "decrqss.sgr", spec = "DCS $ q m ST at power-on answers DCS 1 $ r 0 m ST", gap = GAP_DECRQSS, run = proc(c: ^Ctx) -> bool {
		return rqss(c, "m", "0")
	}},
	{id = "decrqss.sgr-bold", spec = "after SGR 1 answers 0;1 m (esctest test_DECRQSS_SGR)", gap = GAP_DECRQSS, run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[1m")
		return rqss(c, "m", "0;1")
	}},
	{id = "decrqss.sgr-attributes", spec = "bold dim italic underline blink inverse hidden strike overline answer 1;2;3;4;5;7;8;9;53", gap = GAP_DECRQSS, run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[9;8;7;5;4;3;2;1;53m")
		return rqss(c, "m", "0;1;2;3;4;5;7;8;9;53")
	}},
	{id = "decrqss.sgr-underline-shapes", spec = "a double underline answers 21, curly/dotted/dashed answer 4:3/4:4/4:5", gap = GAP_DECRQSS, run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[4:2m")
		if !rqss(c, "m", "0;21") do return false
		feed(c, "\x1b[4:3m")
		if !rqss(c, "m", "0;4:3") do return false
		feed(c, "\x1b[4:5m")
		return rqss(c, "m", "0;4:5")
	}},
	{id = "decrqss.sgr-palette", spec = "palette colours answer 30–37/40–47, 90–97/100–107 and 38:5:n/48:5:n; 37 and 40 are not the defaults", gap = GAP_DECRQSS, run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[31;42m")
		if !rqss(c, "m", "0;31;42") do return false
		feed(c, "\x1b[0;91;102m")
		if !rqss(c, "m", "0;91;102") do return false
		feed(c, "\x1b[0;38;5;200;48;5;17m")
		if !rqss(c, "m", "0;38:5:200;48:5:17") do return false
		feed(c, "\x1b[0;37;40m")
		if !rqss(c, "m", "0;37;40") do return false
		feed(c, "\x1b[39;49m")
		return rqss(c, "m", "0")
	}},
	{id = "decrqss.sgr-direct", spec = "after SGR 0 + 48;2;1;2;3 answers 0;48:2::1:2:3 m (ITU T.416 form Neovim's truecolor probe parses: ^48:2:)", gap = GAP_DECRQSS, run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[0m\x1b[48;2;1;2;3m")
		if !rqss(c, "m", "0;48:2::1:2:3") do return false
		feed(c, "\x1b[38;2;4;5;6m")
		return rqss(c, "m", "0;38:2::4:5:6;48:2::1:2:3")
	}},
	{id = "decrqss.sgr-underline-colour", spec = "an underline colour answers 58:2::r:g:b or 58:5:n", gap = GAP_DECRQSS, run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[4;58;2;7;8;9m")
		if !rqss(c, "m", "0;4;58:2::7:8:9") do return false
		feed(c, "\x1b[58;5;33m")
		return rqss(c, "m", "0;4;58:5:33")
	}},
	{id = "decrqss.sgr-round-trip", spec = "the answer, sent back after SGR 0, sets the same pen (DECRQSS: the reply is the control function)", gap = GAP_DECRQSS, run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[1;3;4:3;53;38;2;10;20;30;48;5;99;58:2::1:2:3mX")
		r := ask(c, "\x1bP$qm\x1b\\")
		if !strings.has_prefix(r, "\x1bP1$r") || !strings.has_suffix(r, "m\x1b\\") { c.why = fmt_q(r, "DCS 1 $ r … m ST"); return false }
		feed(c, "\x1b[0m\x1b[")
		feed(c, r[len("\x1bP1$r"):len(r) - 2])
		feed(c, "Y")
		a, b := dq_cell(c, 0, 0), dq_cell(c, 0, 1)
		da, db := dq_dc(c, 0, 0), dq_dc(c, 0, 1)
		da.link_id, db.link_id = 0, 0
		if a.style != b.style || a.fg != b.fg || a.bg != b.bg || a.flags != b.flags || da != db { c.why = "the replayed pen differs"; return false }
		return true
	}},
	// DECSCUSR: ctlseqs DECRQSS "SP q ⇒ DECSCUSR"; esctest test_DECRQSS_DECSCUSR.
	{id = "decrqss.decscusr", spec = "DCS $ q SP q ST reports the cursor style CSI Ps SP q sets, 1–6", gap = GAP_DECRQSS, run = proc(c: ^Ctx) -> bool {
		for n in ([?]string{"1", "2", "3", "4", "5", "6"}) {
			feed(c, strings.concatenate({"\x1b[", n, " q"}, context.temp_allocator))
			if !rqss(c, " q", n) do return false
		}
		return true
	}},
	{id = "decrqss.decscusr-power-on", spec = "the power-on cursor (blinking block, as DECSCUSR 0) reports 1", gap = GAP_DECRQSS, run = proc(c: ^Ctx) -> bool {
		return rqss(c, " q", "1")
	}},
	// Margins: ctlseqs DECRQSS "r ⇒ DECSTBM", "s ⇒ DECSLRM"; esctest test_DECRQSS_DECSTBM/DECSLRM.
	{id = "decrqss.decstbm", spec = "after DECSTBM 5;6 answers 5;6 r; at power-on the whole screen 1;24 r", gap = GAP_DECRQSS, run = proc(c: ^Ctx) -> bool {
		if !rqss(c, "r", "1;24") do return false
		feed(c, "\x1b[5;6r")
		return rqss(c, "r", "5;6")
	}},
	{id = "decrqss.decslrm", spec = "with DECLRMM set, after DECSLRM 3;4 answers 3;4 s; at power-on 1;80 s", gap = GAP_DECRQSS, run = proc(c: ^Ctx) -> bool {
		if !rqss(c, "s", "1;80") do return false
		feed(c, "\x1b[?69h\x1b[3;4s")
		return rqss(c, "s", "3;4")
	}},
	// Invalid: ctlseqs DECRQSS "DCS 0 $ r ST for invalid requests"; escutil
	// ReadSelectionOrSetting accepts exactly 0$r.
	{id = "decrqss.invalid", spec = "an unknown or unsupported setting answers DCS 0 $ r ST", gap = GAP_DECRQSS, run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1bP$qx\x1b\\", "\x1bP0$r\x1b\\") &&
			expect_reply(c, "\x1bP$q\x1b\\", "\x1bP0$r\x1b\\") &&
			expect_reply(c, "\x1bP$qmm\x1b\\", "\x1bP0$r\x1b\\") &&
			expect_reply(c, "\x1bP$q\"p\x1b\\", "\x1bP0$r\x1b\\") && // DECSCL: Term has no conformance levels
			expect_reply(c, "\x1bP$q\"q\x1b\\", "\x1bP0$r\x1b\\")    // DECSCA: no protected characters
	}},
}

@(test)
test_device_query_conformance :: proc(t: ^testing.T) {
	run_suite(t, "xtgettcap", XTGETTCAP_CASES[:])
	run_suite(t, "decrqss", DECRQSS_CASES[:])
}
