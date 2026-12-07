package conformance

// Colours a program reads and changes, and the theme they start from:
//   xterm ctlseqs "Operating System Commands" —
//     https://invisible-island.net/xterm/ctlseqs/ctlseqs.html
//     Ps = 4 ; c ; spec  change color number c (spec "?" queries it)
//     Ps = 10, 11, 12    the dynamic colours (text fg, text bg, text cursor)
//     Ps = 104 ; c       reset color number c (no c: all of them)
//   xterm 256colres.h — the 6x6x6 cube (0, 95, 135, 175, 215, 255) and the
//     grey ramp 8 + 10n that entries 16-255 start as
//   contour colour palette update notifications —
//     https://contour-terminal.org/vt-extensions/color-palette-update-notifications/
//     CSI ? 996 n → CSI ? 997 ; 1 n (dark) | 2 (light); CSI ? 2031 h/l
//     subscribes to that report, sent when the terminal's palette changes
//
// "The theme" is what the user sees where a program set no colour: the viewer
// tells the core (docs/PROTOCOL.md `V_THEME`); with no viewer the core holds
// ui.TERMINAL_THEME_DEFAULT (Catppuccin Mocha: Text, Base, Blue).

import "core:fmt"
import "core:testing"




// theme_set gives the core the theme a viewer would send: the default theme
// with fg, bg and cursor replaced, and palette entry 1 when p1 is not zero.
// The core cannot be told a theme yet: every case that needs one fails.
theme_set :: proc(c: ^Ctx, fg, bg, cursor: [3]u8, p1: [3]u8 = {}) -> bool {
	c.why = "the core cannot be told the viewer's theme"
	return false
}

// viewer_palette: palette entry i as the viewer holds it, when a program set
// it. Frames carry no palette yet.
viewer_palette :: proc(v: ^Viewer, i: u8) -> (rgb: [3]u8, set: bool) {
	return {}, false
}

LIGHT_BG :: [3]u8{0xee, 0xf1, 0xf5} // Catppuccin Latte Base
LIGHT_FG :: [3]u8{0x4c, 0x4f, 0x69} // Latte Text

COLOR_CASES := [?]Case{
	// The dynamic colours start as the theme's.
	{id = "osc10.default-is-theme-default", spec = "with no viewer, OSC 10 ; ? answers the default theme's foreground (Text #cdd6f4)", gap = "the core answers a fixed default, not the theme's", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b]10;?\x1b\\", "\x1b]10;rgb:cdcd/d6d6/f4f4\x1b\\")
	}},
	{id = "osc11.default-is-theme-default", spec = "with no viewer, OSC 11 ; ? answers the default theme's background (Base #1e1e2e)", gap = "the core answers a fixed default, not the theme's", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b]11;?\x1b\\", "\x1b]11;rgb:1e1e/1e1e/2e2e\x1b\\")
	}},
	{id = "osc12.default-is-theme-default", spec = "with no viewer, OSC 12 ; ? answers the default theme's cursor (Blue #89b4fa)", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b]12;?\x1b\\", "\x1b]12;rgb:8989/b4b4/fafa\x1b\\")
	}},
	{id = "osc11.default-is-theme", spec = "with nothing set, the answer is the background the user sees", gap = "the core does not know the viewer's theme", run = proc(c: ^Ctx) -> bool {
		if !theme_set(c, LIGHT_FG, LIGHT_BG, {1, 2, 3}) do return false
		return expect_reply(c, "\x1b]11;?\x1b\\", "\x1b]11;rgb:eeee/f1f1/f5f5\x1b\\")
	}},
	{id = "osc10.default-is-theme", spec = "with nothing set, the answer is the foreground the user sees", gap = "the core does not know the viewer's theme", run = proc(c: ^Ctx) -> bool {
		if !theme_set(c, LIGHT_FG, LIGHT_BG, {1, 2, 3}) do return false
		return expect_reply(c, "\x1b]10;?\x1b\\", "\x1b]10;rgb:4c4c/4f4f/6969\x1b\\")
	}},
	{id = "osc12.default-is-theme", spec = "with nothing set, the answer is the cursor colour the user sees", gap = "the core does not know the viewer's theme", run = proc(c: ^Ctx) -> bool {
		if !theme_set(c, LIGHT_FG, LIGHT_BG, {1, 2, 3}) do return false
		return expect_reply(c, "\x1b]12;?\x1b\\", "\x1b]12;rgb:0101/0202/0303\x1b\\")
	}},
	{id = "osc11.set-beats-theme", spec = "a colour a program set is answered whatever the theme", gap = "the core does not know the viewer's theme", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]11;#102030\x1b\\")
		if !theme_set(c, LIGHT_FG, LIGHT_BG, {1, 2, 3}) do return false
		return expect_reply(c, "\x1b]11;?\x1b\\", "\x1b]11;rgb:1010/2020/3030\x1b\\")
	}},
	{id = "osc111.back-to-theme", spec = "OSC 111 returns the background to the theme's", gap = "the core does not know the viewer's theme", run = proc(c: ^Ctx) -> bool {
		if !theme_set(c, LIGHT_FG, LIGHT_BG, {1, 2, 3}) do return false
		feed(c, "\x1b]11;#102030\x1b\\\x1b]111\x1b\\")
		return expect_reply(c, "\x1b]11;?\x1b\\", "\x1b]11;rgb:eeee/f1f1/f5f5\x1b\\")
	}},

	// OSC 4: the palette.
	{id = "osc4.query", spec = "OSC 4 ; n ; ? answers the palette entry", gap = "OSC 4/104 are not handled", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b]4;1;?\x1b\\", "\x1b]4;1;rgb:f3f3/8b8b/a8a8\x1b\\")
	}},
	{id = "osc4.query-bel", spec = "a query ending in BEL is answered with BEL", gap = "OSC 4/104 are not handled", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b]4;4;?\x07", "\x1b]4;4;rgb:8989/b4b4/fafa\x07")
	}},
	{id = "osc4.query-cube", spec = "entries 16-231 start as xterm's 6x6x6 cube: 196 is level 5,0,0", gap = "OSC 4/104 are not handled", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b]4;196;?\x1b\\", "\x1b]4;196;rgb:ffff/0000/0000\x1b\\") &&
			expect_reply(c, "\x1b]4;110;?\x1b\\", "\x1b]4;110;rgb:8787/afaf/d7d7\x1b\\")
	}},
	{id = "osc4.query-grey", spec = "entries 232-255 start as the grey ramp 8 + 10n", gap = "OSC 4/104 are not handled", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b]4;232;?\x1b\\", "\x1b]4;232;rgb:0808/0808/0808\x1b\\") &&
			expect_reply(c, "\x1b]4;255;?\x1b\\", "\x1b]4;255;rgb:eeee/eeee/eeee\x1b\\")
	}},
	{id = "osc4.default-is-theme", spec = "an unset base entry is the theme's", gap = "OSC 4/104 are not handled", run = proc(c: ^Ctx) -> bool {
		if !theme_set(c, LIGHT_FG, LIGHT_BG, {1, 2, 3}, {0xd2, 0x0f, 0x39}) do return false
		return expect_reply(c, "\x1b]4;1;?\x1b\\", "\x1b]4;1;rgb:d2d2/0f0f/3939\x1b\\")
	}},
	{id = "osc4.set", spec = "OSC 4 ; c ; spec sets entry c (esctest ChangeColor_RGB)", gap = "OSC 4/104 are not handled", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]4;0;rgb:f0f0/f0f0/f0f0\x1b\\")
		return expect_reply(c, "\x1b]4;0;?\x1b\\", "\x1b]4;0;rgb:f0f0/f0f0/f0f0\x1b\\")
	}},
	{id = "osc4.set-hash", spec = "spec is any XParseColor RGB form: #RGB is the high nibbles", gap = "OSC 4/104 are not handled", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]4;200;#888\x07")
		return expect_reply(c, "\x1b]4;200;?\x07", "\x1b]4;200;rgb:8080/8080/8080\x07")
	}},
	{id = "osc4.multiple", spec = "OSC 4 ; c1 ; spec1 ; c2 ; spec2: each pair, one reply per query (esctest ChangeColor_Multiple)", gap = "OSC 4/104 are not handled", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]4;0;rgb:f0f0/f0f0/f0f0;1;rgb:f0f0/0000/0000\x1b\\")
		return expect_reply(c, "\x1b]4;0;?;1;?\x1b\\", "\x1b]4;0;rgb:f0f0/f0f0/f0f0\x1b\\\x1b]4;1;rgb:f0f0/0000/0000\x1b\\")
	}},
	{id = "osc4.set-beats-theme", spec = "an entry a program set is answered whatever the theme", gap = "OSC 4/104 are not handled", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]4;1;#123456\x1b\\")
		if !theme_set(c, LIGHT_FG, LIGHT_BG, {1, 2, 3}, {0xd2, 0x0f, 0x39}) do return false
		return expect_reply(c, "\x1b]4;1;?\x1b\\", "\x1b]4;1;rgb:1212/3434/5656\x1b\\")
	}},
	{id = "osc4.out-of-range", spec = "an index past 255 ends the control: nothing is set or answered (xterm ChangeAnsiColorRequest)", run = proc(c: ^Ctx) -> bool {
		r := ask(c, "\x1b]4;256;?\x1b\\\x1b]4;256;#fff;1;?\x1b\\")
		if r != "" do c.why = fmt_q(r, "")
		return r == ""
	}},
	{id = "osc4.bad-spec-ends", spec = "a spec that does not parse ends the control (xterm ChangeAnsiColorRequest)", gap = "OSC 4/104 are not handled", run = proc(c: ^Ctx) -> bool {
		r := ask(c, "\x1b]4;1;no-such-colour;2;?\x1b\\")
		if r != "" do c.why = fmt_q(r, "")
		return r == "" && expect_reply(c, "\x1b]4;1;?\x1b\\", "\x1b]4;1;rgb:f3f3/8b8b/a8a8\x1b\\")
	}},
	{id = "osc4.ris-resets", spec = "RIS resets the palette (xterm charproc.c ReallyReset → ResetColorsRequest for the ANSI colours)", gap = "OSC 4/104 are not handled", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]4;1;#123456\x1b\\\x1bc")
		return expect_reply(c, "\x1b]4;1;?\x1b\\", "\x1b]4;1;rgb:f3f3/8b8b/a8a8\x1b\\")
	}},

	// OSC 104: palette resets.
	{id = "osc104.reset", spec = "OSC 104 ; c resets entry c to the theme's (esctest ResetColor_Standard)", gap = "OSC 4/104 are not handled", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]4;1;#aaaabbbbcccc\x1b\\\x1b]104;1\x1b\\")
		return expect_reply(c, "\x1b]4;1;?\x1b\\", "\x1b]4;1;rgb:f3f3/8b8b/a8a8\x1b\\")
	}},
	{id = "osc104.reset-all", spec = "OSC 104 without c resets every entry (esctest ResetColor_All)", gap = "OSC 4/104 are not handled", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]4;3;#aabbcc;200;#010203\x1b\\\x1b]104\x1b\\")
		return expect_reply(c, "\x1b]4;3;?;200;?\x1b\\", "\x1b]4;3;rgb:f9f9/e2e2/afaf\x1b\\\x1b]4;200;rgb:ffff/0000/d7d7\x1b\\")
	}},
	{id = "osc104.only-listed", spec = "OSC 104 ; c1 ; c2 resets those entries only", gap = "OSC 4/104 are not handled", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]4;1;#010101;2;#020202;3;#030303\x1b\\\x1b]104;1;2\x1b\\")
		return expect_reply(c, "\x1b]4;1;?;2;?;3;?\x1b\\", "\x1b]4;1;rgb:f3f3/8b8b/a8a8\x1b\\\x1b]4;2;rgb:a6a6/e3e3/a1a1\x1b\\\x1b]4;3;rgb:0303/0303/0303\x1b\\")
	}},
	{id = "osc104.keeps-dynamic", spec = "OSC 104 resets the palette, not OSC 10/11/12 (those are 110-112)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b]11;#102030\x1b\\\x1b]104\x1b\\")
		return expect_reply(c, "\x1b]11;?\x1b\\", "\x1b]11;rgb:1010/2020/3030\x1b\\")
	}},

	// The palette a program set reaches the viewer, which draws it.
	{id = "osc4.reaches-viewer", spec = "an entry set in the core is the viewer's entry", gap = "OSC 4/104 are not handled", run = proc(c: ^Ctx) -> bool {
		v: Viewer
		viewer_open(&v)
		defer viewer_close(&v)
		feed(c, "\x1b]4;1;#123456;250;#abcdef\x1b\\")
		viewer_push(c, &v)
		one, one_set := viewer_palette(&v, 1)
		far, far_set := viewer_palette(&v, 250)
		_, two_set := viewer_palette(&v, 2)
		c.why = fmt.tprintf("1 %v %v, 250 %v %v, 2 set %v", one, one_set, far, far_set, two_set)
		return one_set && one == {0x12, 0x34, 0x56} && far_set && far == {0xab, 0xcd, 0xef} && !two_set
	}},
	{id = "osc104.reaches-viewer", spec = "an entry reset in the core is the viewer's own again", gap = "OSC 4/104 are not handled", run = proc(c: ^Ctx) -> bool {
		v: Viewer
		viewer_open(&v)
		defer viewer_close(&v)
		feed(c, "\x1b]4;1;#123456;2;#654321\x1b\\")
		viewer_push(c, &v)
		feed(c, "\x1b]104;1\x1b\\")
		viewer_push(c, &v)
		_, one_set := viewer_palette(&v, 1)
		two, two_set := viewer_palette(&v, 2)
		return !one_set && two_set && two == {0x65, 0x43, 0x21}
	}},

	// Mode 2031: the theme's dark or light.
	{id = "2031.theme-query", spec = "CSI ? 996 n answers CSI ? 997 ; 1|2 n", gap = "mode 2031 is not implemented", run = proc(c: ^Ctx) -> bool {
		r := ask(c, "\x1b[?996n")
		return r == "\x1b[?997;1n" || r == "\x1b[?997;2n"
	}},
	{id = "2031.default-dark", spec = "the default theme (Mocha, Base #1e1e2e) is dark: 1", gap = "mode 2031 is not implemented", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b[?996n", "\x1b[?997;1n")
	}},
	{id = "2031.light-theme", spec = "a light theme answers 2", gap = "mode 2031 is not implemented", run = proc(c: ^Ctx) -> bool {
		if !theme_set(c, LIGHT_FG, LIGHT_BG, {1, 2, 3}) do return false
		_ = reply(c)
		return expect_reply(c, "\x1b[?996n", "\x1b[?997;2n")
	}},
	{id = "2031.decrqm", spec = "DECRQM ?2031 answers 2, then 1 after CSI ? 2031 h (ctlseqs DECRQM)", gap = "mode 2031 is not implemented", run = proc(c: ^Ctx) -> bool {
		if !expect_reply(c, "\x1b[?2031$p", "\x1b[?2031;2$y") do return false
		feed(c, "\x1b[?2031h")
		return expect_reply(c, "\x1b[?2031$p", "\x1b[?2031;1$y")
	}},
	{id = "2031.notify", spec = "subscribed (?2031 h), a palette change sends CSI ? 997 ; Ps n unasked", gap = "mode 2031 is not implemented", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?2031h")
		_ = reply(c)
		if !theme_set(c, LIGHT_FG, LIGHT_BG, {1, 2, 3}) do return false
		if r := reply(c); r != "\x1b[?997;2n" {
			c.why = fmt_q(r, "\x1b[?997;2n")
			return false
		}
		if !theme_set(c, {0xcd, 0xd6, 0xf4}, {0x1e, 0x1e, 0x2e}, {1, 2, 3}) do return false
		r := reply(c)
		c.why = fmt_q(r, "\x1b[?997;1n")
		return r == "\x1b[?997;1n"
	}},
	{id = "2031.notify-palette-only", spec = "a palette change that keeps the scheme dark still reports (only when the palette is updated)", gap = "mode 2031 is not implemented", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?2031h")
		_ = reply(c)
		if !theme_set(c, {0xcd, 0xd6, 0xf4}, {0x11, 0x11, 0x1b}, {1, 2, 3}) do return false
		r := reply(c)
		c.why = fmt_q(r, "\x1b[?997;1n")
		return r == "\x1b[?997;1n"
	}},
	{id = "2031.same-theme-silent", spec = "a theme that did not change sends nothing", gap = "mode 2031 is not implemented", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?2031h")
		_ = reply(c)
		if !theme_set(c, {0xcd, 0xd6, 0xf4}, {0x1e, 0x1e, 0x2e}, {0x89, 0xb4, 0xfa}) do return false
		r := reply(c)
		c.why = fmt_q(r, "")
		return r == ""
	}},
	{id = "2031.unsubscribed-silent", spec = "without ?2031 a theme change sends nothing", gap = "mode 2031 is not implemented", run = proc(c: ^Ctx) -> bool {
		if !theme_set(c, LIGHT_FG, LIGHT_BG, {1, 2, 3}) do return false
		r := reply(c)
		c.why = fmt_q(r, "")
		return r == ""
	}},
	{id = "2031.unsubscribe", spec = "CSI ? 2031 l stops the reports", gap = "mode 2031 is not implemented", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?2031h\x1b[?2031l")
		if !theme_set(c, LIGHT_FG, LIGHT_BG, {1, 2, 3}) do return false
		r := reply(c)
		c.why = fmt_q(r, "")
		return r == ""
	}},
	{id = "2031.program-colour-silent", spec = "a program's own OSC 11 is not a palette change of the terminal's: no report", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?2031h")
		_ = reply(c)
		feed(c, "\x1b]11;#ffffff\x1b\\")
		r := reply(c)
		c.why = fmt_q(r, "")
		return r == ""
	}},
	{id = "2031.ris-unsubscribes", spec = "RIS resets ?2031 as it resets every DEC private mode", gap = "mode 2031 is not implemented", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?2031h\x1bc")
		return expect_reply(c, "\x1b[?2031$p", "\x1b[?2031;2$y")
	}},
}

@test
test_conformance_colors :: proc(t: ^testing.T) {
	run_suite(t, "colours", COLOR_CASES[:])
}
