package main

// Panes of the driver and how a spec's "feed" reaches them: as output of
// the pane's program. Each pane runs the spec's shell through `sh -c 'tty >
// <file>; exec <shell>'`, so the driver learns the pane's tty and writes the
// fed bytes to it; they travel holder → core (the only parser) → frames →
// the viewer's Terminal, as any program's output does.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"

import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import client_feat "../../features/session_client"

PANES_MAX :: 16
TTY_WAIT :: 3 * time.Second

Pane_Tty :: struct {
	pane: u32,
	tty:  string, // owned
	file: string, // owned: where the pane wrote it (removed on destroy)
}

// _open_pane opens a pane running d.shell; 0 when it cannot.
_open_pane :: proc(d: ^Driver) -> u32 {
	if d.n_ttys == PANES_MAX do return 0
	file := fmt.aprintf("/tmp/term-driver-%d-%d.tty", posix.getpid(), d.n_ttys)
	argv := []string{"/bin/sh", "-c", `tty > "$0"; exec "$1"`, file, d.shell}
	id := mux_feat.multiplexer_create_terminal_pane(&d.mux, sess_feat.Session_Config{argv = argv, rows = d.rows, cols = d.cols})
	tty := _read_tty(file) if id != 0 else ""
	if tty == "" {
		delete(file)
		return 0
	}
	d.ttys[d.n_ttys] = {id, tty, file}
	d.n_ttys += 1
	// The tty file is written before the shell starts: wait for its prompt,
	// or a spec's first feed races it (05_cursor_modes saw the cursor after
	// the prompt instead of at home).
	_settle(d)
	return id
}

@(private = "file")
_read_tty :: proc(file: string) -> string {
	start := time.tick_now()
	for time.tick_since(start) < TTY_WAIT {
		if b, err := os.read_entire_file(file, context.allocator); err == nil {
			s := strings.trim_space(string(b))
			if strings.has_prefix(s, "/dev/") {
				out := strings.clone(s)
				delete(b)
				return out
			}
			delete(b)
		}
		time.sleep(10 * time.Millisecond)
	}
	return ""
}

// driver_feed writes text to the active pane's tty, then waits for the
// core's frames about it to be applied (they stop coming for FEED_QUIET).
driver_feed :: proc(d: ^Driver, text: string) -> bool {
	tty := ""
	for p in d.ttys[:d.n_ttys] do if p.pane == d.active_pane_id do tty = p.tty
	if tty == "" do return false
	fd := posix.open(strings.clone_to_cstring(tty, context.temp_allocator), {.WRONLY, .NOCTTY})
	if fd < 0 do return false
	for off := 0; off < len(text); {
		n := posix.write(fd, raw_data(text[off:]), uint(len(text)) - uint(off))
		if n <= 0 do break
		off += int(n)
	}
	posix.close(fd)
	_settle(d)
	return true
}

FEED_QUIET :: 150 * time.Millisecond
FEED_WAIT :: 3 * time.Second

// _settle applies frames until some came and then none for FEED_QUIET.
@(private = "file")
_settle :: proc(d: ^Driver) {
	start, last := time.tick_now(), time.Tick{}
	for time.tick_since(start) < FEED_WAIT {
		client_feat.client_pump(&d.client)
		if n, _ := mux_feat.multiplexer_drain_all(&d.mux); n > 0 do last = time.tick_now()
		if last != {} && time.tick_since(last) >= FEED_QUIET do return
		time.sleep(5 * time.Millisecond)
	}
}

_panes_destroy :: proc(d: ^Driver) {
	for p in d.ttys[:d.n_ttys] {
		_ = os.remove(p.file)
		delete(p.tty)
		delete(p.file)
	}
	d.n_ttys = 0
}
