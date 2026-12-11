package feature_session_core_tests

// The theme a viewer draws reaches the program (docs/PROTOCOL.md V_THEME):
// OSC 11 queries answer the background of the attach that owns the session's
// size, Term's default theme when that attach sent none.

import "core:fmt"
import "core:testing"
import client "../../session_client"
import session "../../session"
import proto "../../../../packages/session_wire"
import pal "../../../../packages/vt/palette"
import codec "../../../../packages/ipc/codec"

// The program asks OSC 11 once per byte typed and prints the answer as BG<n>=<rgb>.
@(private = "file")
THEME_PROBE :: "/bin/stty -echo -icanon min 1 time 0; n=0; " +
	"while /bin/dd bs=1 count=1 2>/dev/null >/dev/null; do " +
	"printf '\\033]11;?\\033\\\\'; r=$(/bin/dd bs=25 count=1 2>/dev/null); r=${r#*rgb:}; " +
	"n=$((n+1)); printf 'BG%d=%.14s\\n' \"$n\" \"$r\"; done"

@(private = "file")
_theme_bg :: proc(bg: [3]u8) -> pal.Palette {
	theme := pal.PALETTE_DEFAULT
	theme.background = bg
	return theme
}

// _theme_ask types one byte and waits for answer n: rgb "rrrr/gggg/bbbb".
@(private = "file")
_theme_ask :: proc(v: ^View, s: ^session.Terminal_Session, n: int, bg: [3]u8) -> bool {
	session.session_write_string(s, "\n")
	want := fmt.tprintf("BG%d=%02x%02x/%02x%02x/%02x%02x", n, bg[0], bg[0], bg[1], bg[1], bg[2], bg[2])
	return view_wait_screen(v, s, want, 5000)
}

@(private = "file")
_theme_send :: proc(conn: ^Cli, channel: u32, theme: pal.Palette) {
	b: [proto.THEME_BYTES]u8
	w := codec.wire_writer(b[:])
	proto.enc_theme(&w, {foreground = theme.foreground, background = theme.background, cursor = theme.cursor, palette = theme.palette})
	cli_stream(conn, channel, proto.MSG_V_THEME, codec.wire_bytes_written(&w))
	cli_send(conn, proto.MSG_LIST) // answered after the theme: it was handled
	_, _ = cli_answer(conn, proto.MSG_SESSIONS, 3000)
}

@(test)
test_theme_reaches_the_program :: proc(t: ^testing.T) {
	tiers := tiers_start()
	v := view_open()
	latte := [3]u8{0xef, 0xf1, 0xf5}
	client.client_set_theme(&v.c, _theme_bg(latte)) // before the attach: sent when it binds
	s := view_sh(v, THEME_PROBE)
	id := view_attached(v, s)
	testing.expect(t, _theme_ask(v, s, 1, latte), "the viewer's theme answers OSC 11")

	dark := [3]u8{0x10, 0x11, 0x12}
	client.client_set_theme(&v.c, _theme_bg(dark)) // a change: sent on every attach
	testing.expect(t, _theme_ask(v, s, 2, dark), "a changed theme answers OSC 11")

	// A second controlling attach's theme counts once it owns the size.
	other: Cli
	testing.expect(t, cli_conn(&other), "a second viewer connected")
	channel, attached := cli_attach_channel(&other, id)
	testing.expect(t, attached, "a second viewer attached")
	red := [3]u8{0x80, 0, 0}
	_theme_send(&other, channel, _theme_bg(red))
	testing.expect(t, _theme_ask(v, s, 3, dark), "the window typed last, so it leads: its theme")
	cli_type(&other, channel, "\n") // typing makes the second viewer the size leader
	testing.expect(t, view_wait_screen(v, s, "BG4=8080/0000/0000", 5000), "the size leader's theme answers OSC 11")

	cli_close(&other)
	testing.expect(t, _theme_ask(v, s, 5, dark), "the leader left: the window's theme again")

	view_close(v)
	testing.expect(t, tiers_stop(tiers), "tiers end")
}

// A program that set ?2031 hears the scheme when the theme it sees changes.
@(test)
test_theme_change_reports_mode_2031 :: proc(t: ^testing.T) {
	tiers := tiers_start()
	v := view_open()
	// min 0 time 50: the read gives up after 5 s, so a missing report ends the program.
	s := view_sh(v, "/bin/stty -echo -icanon min 0 time 50; printf '\\033[?2031hREADY\\n'; " +
		"r=$(/bin/dd bs=9 count=1 2>/dev/null); printf 'GOT=%s\\n' \"${r#?}\"; /bin/sleep 1")
	_ = view_attached(v, s)
	testing.expect(t, view_wait_screen(v, s, "READY", 5000), "the program subscribed")
	client.client_set_theme(&v.c, _theme_bg({0xef, 0xf1, 0xf5}))
	testing.expect(t, view_wait_screen(v, s, "GOT=[?997;2n", 5000), "a light theme is reported to the subscriber")
	view_close(v)
	testing.expect(t, tiers_stop(tiers), "tiers end")
}
