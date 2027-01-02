package feature_session_core_tests

// SS25(a): `termctl attach <id>` in a plain terminal. The client
// runs on a PTY; what it writes there goes into a Terminal of Term's own
// playing the host terminal, which must show what the core shows, follow
// typing and a resize, and be given back when Enter `~.` detaches.

import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"
import client_vt "../../client_vt"
import proto "../../../../packages/session_wire"
import rt "../../session_runtime"
import api "../../session_api"
import terminal "../../../../packages/vt"
import pty "../../../../packages/pty"
import pty_posix "../../../../packages/pty/driver/posix"
import ipc "../../../../packages/ipc"
import wait_posix "../../../../packages/wait/driver/posix"

@(private = "file")
_Host :: struct {
	master, slave: posix.FD,
	term:          terminal.Terminal,
	all:           [dynamic]u8, // every byte the client wrote
	id:            u32,
	end:           client_vt.End,
	done:          bool,
}

@(private = "file")
_host_open :: proc(h: ^_Host, rows, cols: u16) -> bool {
	h.master = posix.posix_openpt({.RDWR, .NOCTTY})
	if h.master < 0 || posix.grantpt(h.master) != .OK || posix.unlockpt(h.master) != .OK do return false
	h.slave = posix.open(posix.ptsname(h.master), {.RDWR, .NOCTTY})
	if h.slave < 0 do return false
	_ = pty.set_size(pty_posix.fd_pty(h.master), cols, rows, 0, 0)
	flags := posix.fcntl(h.master, .GETFL)
	posix.fcntl(h.master, .SETFL, flags | posix.O_NONBLOCK)
	terminal.terminal_init(&h.term, int(rows), int(cols))
	return true
}

// _pump feeds what the client wrote into the host for up to ms, until the
// host's screen shows want ("" = just the time).
@(private = "file")
_pump :: proc(h: ^_Host, want: string, ms: int) -> bool {
	deadline := time.tick_now()._nsec + i64(ms) * 1_000_000
	for {
		n := _pump_read(h)
		if want != "" && strings.contains(_screen(&h.term), want) do return true
		if time.tick_now()._nsec >= deadline do return want == ""
		if n <= 0 do time.sleep(5 * time.Millisecond)
	}
}

// _pump_read takes what the host's PTY holds now into the host (0: nothing).
@(private = "file")
_pump_read :: proc(h: ^_Host) -> int {
	buf: [16384]u8
	n := posix.read(h.master, raw_data(buf[:]), len(buf))
	if n <= 0 do return 0
	terminal.terminal_feed_bytes(&h.term, buf[:n])
	append(&h.all, ..buf[:n])
	return n
}

@(private = "file")
_screen :: proc(t: ^terminal.Terminal) -> string {
	b := strings.builder_make(context.temp_allocator)
	for r in 0 ..< t.rows {
		line := strings.builder_make(context.temp_allocator)
		for c in 0 ..< t.cols do terminal.terminal_cell_append_utf8(&line, &t.egc_pool, terminal.terminal_get_cell(t, r, c))
		strings.write_string(&b, strings.trim_right_space(strings.to_string(line)))
		strings.write_byte(&b, '\n')
	}
	return strings.trim_right(strings.to_string(b), "\n")
}

@(private = "file")
_same_as_core :: proc(t: ^testing.T, h: ^_Host, loc := #caller_location) -> bool {
	core := strings.trim_right(cli_screen(h.id), "\n")
	lines := strings.split(core, "\n", context.temp_allocator)
	for &l in lines do l = strings.trim_right_space(l)
	want := strings.trim_right(strings.join(lines, "\n", context.temp_allocator), "\n")
	return testing.expectf(t, _screen(&h.term) == want, "host:\n%s\ncore:\n%s", _screen(&h.term), want, loc = loc)
}

@(test)
test_ss25_client_vt_shows_a_session_in_a_plain_terminal :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	c: ipc.Client
	if !testing.expect(t, rt.session_open(&c, .Cli, false).kind == .None, "cli") do return
	spec: proto.Spawn_Msg
	argv := [?]string{"/bin/sh", "-c", "printf '\\033[1;32mREADY\\033[0m\\n'; exec /bin/cat"}
	for a, i in argv do spec.argv[i] = a
	spec.argc, spec.cols, spec.rows = len(argv), 60, 12
	h := new(_Host)
	defer free(h)
	id, err := api.api_new(&c, &spec)
	ipc.client_close(&c)
	if !testing.expect(t, err.kind == .None && _host_open(h, 12, 60), "session and host") do return
	defer { terminal.terminal_destroy(&h.term); delete(h.all); posix.close(h.master); posix.close(h.slave) }
	h.id = id
	th := thread.create_and_start_with_poly_data(h, proc(h: ^_Host) {
		slave_s := wait_posix.fd_stream(h.slave)
		h.end, _ = client_vt.client_vt_run(h.id, slave_s, slave_s)
		sync.atomic_store(&h.done, true)
	})
	defer { thread.join(th); thread.destroy(th) }
	if !testing.expect(t, _pump(h, "READY", 5000), "the host shows the session") || !_same_as_core(t, h) {
		posix.write(h.master, raw_data(string("\r~.")), 3)
		return
	}
	// typing reaches the program; its echo comes back on the host
	posix.write(h.master, raw_data(string("typed here\r")), 11)
	testing.expect(t, _pump(h, "typed here", 5000), "typed text is echoed on the host")
	_same_as_core(t, h)
	// the host is resized: the session follows, the host is redrawn at the new size
	_ = pty.set_size(pty_posix.fd_pty(h.master), 50, 10, 0, 0)
	_pump(h, "", 600)
	terminal.terminal_resize(&h.term, 10, 50)
	posix.write(h.master, raw_data(string("after\r")), 6)
	testing.expect(t, _pump(h, "after", 5000), "typing after a resize")
	rows: [16]proto.Session_Row
	for row in cli_list_rows(rows[:]) do if row.id == id {
		testing.expectf(t, row.cols == 50 && row.rows == 10, "the session follows the host: %dx%d", row.cols, row.rows)
	}
	_same_as_core(t, h)
	// Enter then ~. detaches and gives the host back
	posix.write(h.master, raw_data(string("\r~.")), 3)
	for i := 0; i < 400 && !sync.atomic_load(&h.done); i += 1 do _pump(h, "", 10)
	testing.expect(t, sync.atomic_load(&h.done) && h.end == .Detached, "Enter ~. detaches")
	// client_vt wrote its last bytes before done was set: they are in the
	// PTY, though the loop above may have stopped before reading them.
	for _pump_read(h) > 0 {}
	testing.expect(t, strings.has_suffix(string(h.all[:]), "\x1b[?1049l"), "the host gets its main screen back")
	testing.expect(t, wait_cli_screen(id, "after"), "the session lives on after the detach")
}

// The detach keys are SSH's: `~.` at the start of a line; `~~` sends `~`; a
// `~` inside a line, or followed by another key, is typed as it is.
@(test)
test_ss25_detach_keys :: proc(t: ^testing.T) {
	cases := [?]struct{ typed, kept: string, detach: bool }{
		{"~.", "", true},
		{"ls\r~.rest", "ls\r", true},
		{"a~.b", "a~.b", false},
		{"~~x", "~x", false},
		{"~x", "~x", false},
		{"\r~\r", "\r~\r", false},
	}
	for c in cases {
		d: client_vt.Detach
		keep := make([dynamic]u8, context.temp_allocator)
		got := client_vt.detach_filter(&d, transmute([]u8)c.typed, &keep)
		testing.expectf(t, got == c.detach && string(keep[:]) == c.kept, "%q: detach %v kept %q", c.typed, got, string(keep[:]))
	}
}
