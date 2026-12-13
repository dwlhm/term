package feature_session_core_tests

// Handover of bound surfaces: when core restarts, surface image binding survives
// and if the bound image is skipped (> 4 MiB), OSC 8400;9 resize event is sent to app.

import "core:testing"
import client "../../session_client"

@(test)
test_core_restart_surface_binding_requests_skipped_frame :: proc(t: ^testing.T) {
	tiers := tiers_start()
	v := view_open()
	// Script creates popup surface 5 (req_w=40, req_h=12), binds to image 99 (canvas),
	// and reads stdin byte-by-byte echoing received bytes in hex (POSIX-portable: Ubuntu /bin/sh is dash, which has no `read -n`).
	script := `stty raw -echo; exec python3 -c "import sys; sys.stdout.write('\x1b]8400;3;5;40;12;0;0;0;10;1;0\x1b\\\\\x1b]8400;10;5;99;1\x1b\\\\READY\n'); sys.stdout.flush()
while True:
 b = sys.stdin.buffer.read(1)
 if not b: break
 sys.stdout.write(f'[{b[0]:02X}]'); sys.stdout.flush()"`
	s := view_sh(v, script)
	id := view_attached(v, s)
	testing.expect(t, id > 0, "session attached")

	testing.expect(t, view_wait_screen(v, s, "READY", 5000), "script ready")

	tiers_core_restart_stop(tiers)
	testing.expect(t, view_wait(v, .Core_Lost) >= 0, "viewer notices the core is gone")
	tiers_core_start(tiers)
	testing.expect(t, client.client_reconnect(&v.c), "reconnect")
	testing.expect(t, view_attached(v, s) == id, "the same session is attached again")

	// ESC ] 8 4 0 0 ; 9 ; 5 ; 4 0 ; 1 2 ESC \ in hex:
	// 1B 5D 38 34 30 30 3B 39 3B 35 3B 34 30 3B 31 32 1B 5C
	want_hex := "[1B][5D][38][34][30][30][3B][39][3B][35][3B][34][30][3B][31][32][1B][5C]"
	testing.expectf(t, view_wait_screen(v, s, want_hex, 5000), "app received 8400;9 event after restore, got screen:\n%s", screen_text(s))

	view_close(v)
	testing.expect(t, tiers_stop(tiers), "tiers end")
}
