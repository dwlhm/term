package state_sync_tests

// State-sync attaches through the real tiers (S4a): ATTACH with STATE_SYNC
// gets frames on the attach channel, a mirror built from them reads like the
// core's snapshot, semantic input reaches the program, an observer's does not.

import "core:os"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import ss ".."
import wire "../wire"
import ie "../../../src/core/terminal/input_encode"
import proto "../../../src/features/session_proto"
import ipc "../../../src/platform/ipc"
import rig "../../../src/features/session_core/tests"
import session "../../../src/features/session"
import grid "../../../src/core/terminal/grid"
import core_terminal "../../../src/core/terminal"

@(private = "file")
_Sync_Client :: struct {
	cli:     rig.Cli,
	channel: u32,
	granted: ss.Caps,
	stream:  [dynamic]u8,
	msg:     [dynamic]u8,
	mirror:  ss.Screen_Mirror,
}

@(private = "file")
_sync_attach :: proc(t: ^testing.T, sc: ^_Sync_Client, id: u32, observe := false, budget_min: u64 = 0) -> bool {
	if !testing.expect(t, rig.cli_conn(&sc.cli), "connected") do return false
	b: [64]u8
	w := ipc.wire_writer(b[:])
	caps := ss.Caps{.State_Sync, .Semantic_Input}
	m := proto.Attach_Msg{id = id, size = {cols = 40, rows = 8}, observe = observe, caps = transmute(u64)caps, model = ss.model_pack(ss.MODEL_VERSION)}
	if budget_min != 0 do m.budget_min, m.budget_max = budget_min, ss.DEFAULT_HISTORY_MAX
	proto.enc_attach(&w, m)
	rig.cli_send(&sc.cli, proto.MSG_ATTACH, ipc.wire_bytes_written(&w))
	f, ok := rig.cli_answer(&sc.cli, proto.MSG_ATTACHED, 3000)
	if !testing.expect(t, ok && f.kind == proto.MSG_ATTACHED, "attached") do return false
	r := ipc.wire_reader(f.payload)
	_, sc.channel = ipc.wr_u32(&r), ipc.wr_u32(&r)
	sc.granted = transmute(ss.Caps)ipc.wr_u64(&r)
	_ = ss.mirror_init(&sc.mirror, {0, ss.DEFAULT_HISTORY_MAX})
	return testing.expect(t, .State_Sync in sc.granted, "STATE_SYNC granted")
}

@(private = "file")
_sync_close :: proc(sc: ^_Sync_Client) {
	rig.cli_close(&sc.cli)
	ss.mirror_destroy(&sc.mirror)
	delete(sc.stream)
	delete(sc.msg)
}

// _sync_pump applies frames for up to ms, acknowledging each, until the
// mirror's screen contains want.
@(private = "file")
_sync_pump :: proc(t: ^testing.T, sc: ^_Sync_Client, want: string, ms: int) -> bool {
	deadline := time.tick_now()._nsec + i64(ms) * 1_000_000
	for time.tick_now()._nsec < deadline {
		if strings.contains(_screen(sc), want) do return true
		f, got := rig.cli_frame(&sc.cli, 50)
		if !got || f.kind != ipc.STREAM_DATA || f.channel != sc.channel do continue
		append(&sc.stream, ..f.payload)
		rig.cli_ack(&sc.cli, sc.channel, len(f.payload))
		for wire.take_message(&sc.stream, &sc.msg) == .Message {
			frame: ss.Frame
			if !testing.expect(t, wire.decode_frame(sc.msg[:], &frame, context.temp_allocator), "frame decodes") do return false
			if !testing.expect_value(t, ss.mirror_apply(&sc.mirror, &frame), ss.Error.None) do return false
			ack := make([dynamic]u8, context.temp_allocator)
			wire.encode_ack(frame.seq, &ack)
			rig.cli_stream(&sc.cli, sc.channel, proto.MSG_V_FRAME_ACK, ack[:])
		}
	}
	return strings.contains(_screen(sc), want)
}

@(private = "file")
_screen :: proc(sc: ^_Sync_Client) -> string {
	b := strings.builder_make(context.temp_allocator)
	mg := ss.mirror_grid(&sc.mirror, 0)
	if mg == nil do return ""
	for row in 0 ..< int(mg.rows) {
		if r, ok := ss.mirror_row(&sc.mirror, 0, row); ok do strings.write_string(&b, row_text(r))
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

@(private = "file")
_type :: proc(sc: ^_Sync_Client, text: string) {
	for ch in text {
		ev := ie.Key_Event{key = .Enter, kind = .Press} if ch == '\r' else ie.Key_Event{key = .Char, char = ch, kind = .Press}
		out := make([dynamic]u8, context.temp_allocator)
		wire.encode_input(ev, 0, &out)
		rig.cli_stream(&sc.cli, sc.channel, proto.MSG_V_EVENT, out[:])
	}
}

@(test)
test_sync_attach_mirror_matches_snapshot :: proc(t: ^testing.T) {
	tiers := rig.tiers_start()
	defer rig.tiers_stop(tiers)
	v := rig.view_open()
	defer rig.view_close(v)
	sess := rig.view_sh(v, "printf 'one\\ntwo\\n\\033[1mBOLD\\033[0m READY'; sleep 30", cols = 40, rows = 8)
	id := rig.view_attached(v, sess)
	if !testing.expect(t, id != 0, "session up") do return
	rig.view_wait_screen(v, sess, "READY")
	sc: _Sync_Client
	defer _sync_close(&sc)
	if !_sync_attach(t, &sc, id) do return
	if !testing.expect(t, _sync_pump(t, &sc, "READY", 5000), "the mirror shows the screen") do return
	snap, _, ok := rig.cli_snapshot(id)
	if !testing.expect(t, ok, "snapshot") do return
	for sr, i in snap.screen {
		b := strings.builder_make(context.temp_allocator)
		for run in sr.runs do strings.write_string(&b, run.text)
		mr, _ := ss.mirror_row(&sc.mirror, 0, i)
		testing.expectf(t, row_text(mr) == strings.to_string(b), "row %d: mirror %q, snapshot %q", i, row_text(mr), strings.to_string(b))
	}
}

@(test)
test_sync_attach_semantic_input_and_observer :: proc(t: ^testing.T) {
	tiers := rig.tiers_start()
	defer rig.tiers_stop(tiers)
	v := rig.view_open()
	defer rig.view_close(v)
	sess := rig.view_spawn(v, {"/bin/cat"}, cols = 40, rows = 8)
	id := rig.view_attached(v, sess)
	if !testing.expect(t, id != 0, "session up") do return
	watcher: _Sync_Client
	defer _sync_close(&watcher)
	if !_sync_attach(t, &watcher, id, observe = true) do return
	_type(&watcher, "IGNORED\r")
	typist: _Sync_Client
	defer _sync_close(&typist)
	if !_sync_attach(t, &typist, id) do return
	_type(&typist, "HELLO\r")
	if !testing.expect(t, _sync_pump(t, &typist, "HELLO\nHELLO", 5000), "cat echoes the typed line") do return
	testing.expect(t, !strings.contains(_screen(&typist), "IGNORED"), "an observer's typing never reaches the program")
}

// The session client the GUI uses (TERM_STATE_SYNC=1): its sessions fill
// their Terminal from frames instead of parsing, and typed bytes still reach
// the program.
@(test)
test_sync_session_client_path :: proc(t: ^testing.T) {
	os.set_env("TERM_STATE_SYNC", "1")
	defer os.unset_env("TERM_STATE_SYNC")
	tiers := rig.tiers_start()
	defer rig.tiers_stop(tiers)
	v := rig.view_open()
	defer rig.view_close(v)
	sess := rig.view_spawn(v, {"/bin/cat"}, cols = 40, rows = 8)
	if !testing.expect(t, rig.view_attached(v, sess) != 0, "session up") do return
	if !testing.expect(t, sess.sync != nil, "the core granted STATE_SYNC") do return
	session.session_write_string(sess, "\x1b[1mBOLD\x1b[0m typed\r")
	if !testing.expect(t, rig.view_wait_screen(v, sess, "BOLD typed", 5000), "the frames show the echo") do return
	// Row 0 is the tty's echo (^[[1m…); row 1 is what cat printed, in bold.
	row := grid.grid_get_row(&sess.term.grid, 1)
	testing.expect(t, row.cells[0].char == 'B' && .Bold in row.cells[0].style, "styles arrive as cells")
}

// The GUI's path: after a resize (a split) the viewer's history comes back.
@(test)
test_sync_history_returns_after_resize :: proc(t: ^testing.T) {
	os.set_env("TERM_STATE_SYNC", "1")
	defer os.unset_env("TERM_STATE_SYNC")
	tiers := rig.tiers_start()
	defer rig.tiers_stop(tiers)
	v := rig.view_open()
	defer rig.view_close(v)
	sess := rig.view_sh(v, "seq 1 300; echo DONE; sleep 30", cols = 40, rows = 8)
	if !testing.expect(t, rig.view_attached(v, sess) != 0, "session up") do return
	if !testing.expect(t, rig.view_wait_screen(v, sess, "DONE", 5000), "output shown") do return
	session.session_resize(sess, 30, 8, 0, 0)
	deadline := time.tick_now()._nsec + 5_000_000_000
	for sess.term.grid.history_count < 250 && time.tick_now()._nsec < deadline do rig.view_pump(v, 20)
	g := &sess.term.grid
	if !testing.expectf(t, g.history_count >= 250, "history back: %d rows", g.history_count) do return
	testing.expect_value(t, _history_text(sess, -g.history_count), "1")
}

@(private = "file")
_history_text :: proc(sess: ^session.Terminal_Session, row: int) -> string {
	gr := grid.grid_get_row(&sess.term.grid, row)
	if gr == nil do return "<none>"
	b := strings.builder_make(context.temp_allocator)
	for c in gr.cells do strings.write_rune(&b, rune(c.char) if c.char != 0 else ' ')
	return strings.trim_right(strings.to_string(b), " ")
}

// A client with a small budget fetches older history with HISTORY_REQ.
@(test)
test_sync_history_request :: proc(t: ^testing.T) {
	tiers := rig.tiers_start()
	defer rig.tiers_stop(tiers)
	v := rig.view_open()
	defer rig.view_close(v)
	sess := rig.view_sh(v, "seq 1 200; echo DONE; sleep 30", cols = 40, rows = 8)
	id := rig.view_attached(v, sess)
	if !testing.expect(t, id != 0 && rig.view_wait_screen(v, sess, "DONE", 5000), "session up") do return
	sc: _Sync_Client
	defer _sync_close(&sc)
	if !_sync_attach(t, &sc, id, budget_min = 64) do return
	if !_sync_pump(t, &sc, "DONE", 5000) do return
	_, held := ss.mirror_line(&sc.mirror, 0, 5)
	if !testing.expect(t, !held, "a small budget leaves old lines at the core") do return
	b: [16]u8
	w := ipc.wire_writer(b[:])
	ipc.ww_i64(&w, 0); ipc.ww_i64(&w, 50)
	rig.cli_stream(&sc.cli, sc.channel, proto.MSG_V_HISTORY_REQ, ipc.wire_bytes_written(&w))
	deadline := time.tick_now()._nsec + 3_000_000_000
	for !held && time.tick_now()._nsec < deadline {
		_ = _sync_pump(t, &sc, "never", 50)
		_, held = ss.mirror_line(&sc.mirror, 0, 5)
	}
	row, _ := ss.mirror_line(&sc.mirror, 0, 5)
	testing.expect_value(t, row_text(row), "6")
}

// Title and notifications a program sends reach the GUI's session in frames.
@(test)
test_sync_title_and_notify_reach_the_viewer :: proc(t: ^testing.T) {
	os.set_env("TERM_STATE_SYNC", "1")
	defer os.unset_env("TERM_STATE_SYNC")
	tiers := rig.tiers_start()
	defer rig.tiers_stop(tiers)
	v := rig.view_open()
	defer rig.view_close(v)
	sess := rig.view_sh(v, "printf '\\033]2;My Title\\007\\033]9;build done\\007READY'; sleep 30", cols = 40, rows = 8)
	if !testing.expect(t, rig.view_attached(v, sess) != 0 && sess.sync != nil, "state-sync session up") do return
	if !testing.expect(t, rig.view_wait_screen(v, sess, "READY", 5000), "screen shown") do return
	testing.expect_value(t, string(sess.term.title_buf[:sess.term.title_len]), "My Title")
	notif, ok := session.session_take_notification(sess)
	if !testing.expect(t, ok, "the notification arrived") do return
	testing.expect_value(t, string(notif.body_buf[:notif.body_len]), "build done")
}

// OSC 8400 through the GUI's path: the core's popup shows up in the viewer;
// resizing and closing it from the viewer go to the core, which applies them
// and sends the result back (the viewer never lays out or closes on its own).
@(test)
test_sync_surfaces_follow_the_core :: proc(t: ^testing.T) {
	os.set_env("TERM_STATE_SYNC", "1")
	defer os.unset_env("TERM_STATE_SYNC")
	tiers := rig.tiers_start()
	defer rig.tiers_stop(tiers)
	v := rig.view_open()
	defer rig.view_close(v)
	sess := rig.view_sh(v, "printf 'root\\033]8400;3;7;12;3;0;0;0;5;2;1;eA==\\007popup'; sleep 30", cols = 40, rows = 10)
	if !testing.expect(t, rig.view_attached(v, sess) != 0 && sess.sync != nil, "state-sync session up") do return
	if !testing.expect(t, _wait(v, sess, proc(s: ^session.Terminal_Session) -> bool { return core_terminal.terminal_surface_find(&s.term, 7) != nil }), "popup 7 mirrored") do return
	_ = session.session_resize_pane(sess, 7, 20, 4)
	resized := proc(s: ^session.Terminal_Session) -> bool {
		p := core_terminal.terminal_surface_find(&s.term, 7)
		return p != nil && p.grid.col_count == 20 && p.grid.row_count == 4
	}
	if !testing.expect(t, _wait(v, sess, resized), "the core resized popup 7 to 20x4") do return
	session.session_close_pane(sess, 7)
	testing.expect(t, _wait(v, sess, proc(s: ^session.Terminal_Session) -> bool { return core_terminal.terminal_surface_find(&s.term, 7) == nil }), "the core closed popup 7")
}

@(private = "file")
_wait :: proc(v: ^rig.View, sess: ^session.Terminal_Session, ok: proc(s: ^session.Terminal_Session) -> bool) -> bool {
	deadline := time.tick_now()._nsec + 5_000_000_000
	for !ok(sess) && time.tick_now()._nsec < deadline do rig.view_pump(v, 20)
	return ok(sess)
}

// SS33: a viewer of another model minor (before 1.0: unstable) is refused
// with both versions named; one of another patch gets state sync.
@(test)
test_ss33_model_versions :: proc(t: ^testing.T) {
	tiers := rig.tiers_start()
	defer testing.expect(t, rig.tiers_stop(tiers), "tiers end")
	v := rig.view_open()
	s := rig.view_sh(v, "echo READY; /bin/sleep 100")
	id := rig.view_attached(v, s)
	defer rig.view_close(v)
	attach :: proc(t: ^testing.T, id: u32, model: ss.Model_Version) -> (f: rig.Cli_Frame, ok: bool) {
		conn: rig.Cli
		if !rig.cli_conn(&conn) do return
		defer rig.cli_close(&conn)
		b: [64]u8
		w := ipc.wire_writer(b[:])
		caps := ss.Caps{.State_Sync, .Semantic_Input}
		proto.enc_attach(&w, {id = id, size = {cols = 40, rows = 8}, caps = transmute(u64)caps, model = ss.model_pack(model)})
		rig.cli_send(&conn, proto.MSG_ATTACH, ipc.wire_bytes_written(&w))
		f, ok = rig.cli_answer(&conn, proto.MSG_ATTACHED, 3000)
		f.payload = slice.clone(f.payload, context.temp_allocator)
		return
	}
	ours := ss.MODEL_VERSION
	f, ok := attach(t, id, {ours.major, ours.minor + 1, 0})
	testing.expectf(t, ok && f.kind == proto.MSG_FAIL && strings.contains(string(f.payload), fmt.tprintf("client %d.%d.0, core %d.%d.%d", ours.major, ours.minor + 1, ours.major, ours.minor, ours.patch)), "another minor is refused, naming both: %q", string(f.payload))
	f2, ok2 := attach(t, id, {ours.major, ours.minor, ours.patch + 1})
	testing.expect(t, ok2 && f2.kind == proto.MSG_ATTACHED, "another patch gets state sync")
}
