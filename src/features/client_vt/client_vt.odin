package feature_client_vt

// `termctl attach <id>`: a session of Term shown in the terminal
// this runs in (SSH, a tmux pane, any terminal) through the VT encoding of
// the model (state_sync/vt). Thin on purpose (spec 2, S8): no parser, no
// history; what is typed goes to the core as raw input, which the core
// sanitizes for the program's modes (D7, SS26). Enter then `~.` detaches.

import "core:c"
import "core:mem/virtual"
import "core:sys/posix"
import "core:time"
import ss "../../../packages/state_sync"
import vt "../../../packages/state_sync/vt"
import wire "../../../packages/state_sync/wire"
import proto "../../../packages/session_wire"
import rt "../session_runtime"
import ipc "../../../packages/ipc"
import pty "../../../packages/pty"
import wait "../../../packages/wait"

// CLIENT_VT_HISTORY: history the core keeps sending this client (none: the
// host terminal's scrollback is the host's own business).
CLIENT_VT_HISTORY :: ss.History_Budget{0, 64 << 10}

Client :: struct {
	link:     ipc.Client,
	channel:  u32,
	in_fd:    posix.FD, // a dup of the terminal: a poll watch cannot be fd 0
	out_fd:   posix.FD,
	tty_dev:  pty.Tty,
	tty:      pty.Tty_Saved,
	size:     proto.Size_Msg,
	mirror:   ss.Screen_Mirror,
	v:        vt.Vt,
	stream:   [dynamic]u8, // DATA not yet a whole message
	msg:      [dynamic]u8,
	out:      [dynamic]u8,
	events:   [dynamic]ss.Event,
	arena:    virtual.Arena, // one decoded frame
	detach:             Detach,
	osc:                rt.Osc_Scanner,
	esc_deadline_ns:    i64,
	bridge:             rt.Bridge_Proc,
	bridge_cooldown_ns: i64,
	bridge_in_buf:      [64 * 1024]u8,
	bridge_in_len:      int,
	end:                Maybe(End), // set once: the run is over
}

// End: why client_vt_run returned.
End :: enum u8 {
	Detached,      // Enter, then `~.`
	Terminal_Gone, // the terminal closed
	Session_Ended,
	Core_Gone,     // the session link broke
	Stream_Broken, // the state-sync stream could not be read
	No_Terminal,   // in_fd is not a terminal: nothing was opened
	Not_Served,    // the core serves no state sync
	Open_Failed,   // the link or the attach failed (err says why)
}

// client_vt_run shows session id until it ends or the person detaches; the
// terminal is given back before it returns. err is set for .Open_Failed.
client_vt_run :: proc(id: u32, in_fd, out_fd: posix.FD) -> (end: End, err: ipc.Error) {
	if !posix.isatty(in_fd) do return .No_Terminal, {}
	cl := new(Client)
	defer free(cl)
	cl.out_fd, cl.in_fd = out_fd, posix.dup(in_fd)
	if cl.in_fd >= 0 do _ = posix.fcntl(cl.in_fd, .SETFD, c.int(posix.FD_CLOEXEC))
	defer posix.close(cl.in_fd)
	defer _close(cl)
	in_s := wait.Stream{_raw = uintptr(in_fd) + 1} if in_fd >= 0 else {}
	out_s := wait.Stream{_raw = uintptr(out_fd) + 1} if out_fd >= 0 else {}
	cl.tty_dev, _ = pty.tty_from_stream(in_s, out_s)
	if err = _open(cl, id); err.kind != .None || cl.end != nil do return cl.end.? or_else .Open_Failed, err
	if !pty.tty_raw_enter(cl.tty_dev, &cl.tty) do return .No_Terminal, {}
	defer pty.tty_raw_exit(cl.tty_dev, &cl.tty)
	vt.vt_begin(&cl.v, int(cl.size.rows), int(cl.size.cols), &cl.out)
	_flush(cl)
	_bridge_announce(cl)
	for cl.end == nil do _step(cl)
	// Synchronous bridge teardown before leaving raw mode so no in-flight OSC
	// bytes leak into the outer shell's stdin.
	rt.bridge_proc_stop(&cl.bridge)
	vt.vt_end(&cl.v, &cl.out)
	_flush(cl)
	return cl.end.(End), {}
}

// end_text: what a person reads when a run ends (not for .Open_Failed).
end_text :: proc(end: End) -> string {
	switch end {
	case .Detached:      return "detached"
	case .Terminal_Gone: return "the terminal closed"
	case .Session_Ended: return "the session ended"
	case .Core_Gone:     return "the session core is gone"
	case .Stream_Broken: return "the state-sync stream broke"
	case .No_Terminal:   return "this is not a terminal"
	case .Not_Served:    return "the session core does not serve state sync"
	case .Open_Failed:   return "cannot attach"
	}
	return ""
}

// _step waits for the core, keyboard/OSC stdin, or the local term-bridge helper.
@(private = "file")
_step :: proc(cl: ^Client) {
	pfd, _, ok := ipc.client_pollfd(&cl.link)
	if !ok {
		cl.end = .Core_Gone
		return
	}
	fds: [4]posix.pollfd
	fds[0] = pfd
	fds[1] = {fd = cl.in_fd, events = {.IN}}
	n_fds := posix.nfds_t(2)
	out_idx, in_idx := -1, -1
	if cl.bridge.active && cl.bridge.out_fd >= 0 {
		out_idx = int(n_fds)
		fds[n_fds] = {fd = cl.bridge.out_fd, events = {.IN}}
		n_fds += 1
	}
	if cl.bridge.active && cl.bridge.in_fd >= 0 && cl.bridge_in_len > 0 {
		in_idx = int(n_fds)
		fds[n_fds] = {fd = cl.bridge.in_fd, events = {.OUT}}
		n_fds += 1
	}
	timeout_ms: c.int = 100
	if cl.osc.esc_pending {
		now_ns := time.tick_now()._nsec
		if cl.esc_deadline_ns <= now_ns {
			timeout_ms = 0
		} else {
			rem_ms := (cl.esc_deadline_ns - now_ns + 999_999) / 1_000_000
			timeout_ms = c.int(min(rem_ms, 15))
		}
	}
	rc := posix.poll(raw_data(fds[:]), n_fds, timeout_ms)
	if rc < 0 && posix.errno() != .EINTR {
		cl.end = .Core_Gone
		return
	}
	if cl.osc.esc_pending && time.tick_now()._nsec >= cl.esc_deadline_ns {
		_flush_pending_esc(cl)
	}
	if rc > 0 && fds[1].revents & {.IN, .HUP, .ERR} != {} {
		_on_keys(cl)
	}
	if rc > 0 && out_idx >= 0 && fds[out_idx].revents & {.IN, .HUP, .ERR} != {} {
		_bridge_read_out(cl)
	}
	if rc > 0 && in_idx >= 0 && fds[in_idx].revents & {.OUT, .HUP, .ERR} != {} {
		_bridge_flush_in(cl)
	}
	// Drain any ready core frames (and drive keepalives on timeout).
	for cl.end == nil {
		ev, err := ipc.client_poll(&cl.link, ipc.NO_WAIT)
		switch {
		case err.kind == .Timeout:
			break
		case err.kind != .None:
			cl.end = .Core_Gone
			return
		case:
			_event(cl, ev)
		}
		if err.kind == .Timeout do break
	}
	_follow_size(cl)
	free_all(context.temp_allocator)
}

@(private = "file")
_event :: proc(cl: ^Client, ev: ipc.Client_Event) {
	#partial switch e in ev {
	case ipc.Stream_Data:
		if e.channel != cl.channel do return
		append(&cl.stream, ..e.bytes)
		ipc.client_stream_ack(&cl.link, cl.channel, len(e.bytes))
		_frames(cl)
	case ipc.Stream_End:
		if e.channel != cl.channel do return
		cl.end = .Session_Ended
	}
}

// _frames applies every whole frame in the stream and shows it.
@(private = "file")
_frames :: proc(cl: ^Client) {
	for {
		switch wire.take_message(&cl.stream, &cl.msg) {
		case .Need_More: return
		case .Broken:
			cl.end = .Stream_Broken
			return
		case .Message:
			_frame(cl)
		}
	}
}

@(private = "file")
_frame :: proc(cl: ^Client) {
	defer virtual.arena_free_all(&cl.arena)
	f: ss.Frame
	if !wire.decode_frame(cl.msg[:], &f, virtual.arena_allocator(&cl.arena)) do return // pixels or a kind from a newer core
	epoch := cl.mirror.epoch
	clear(&cl.events)
	if ss.mirror_apply(&cl.mirror, &f, &cl.events) != .None do return
	vt.vt_frame(&cl.v, &cl.mirror, &f, cl.mirror.epoch != epoch, cl.events[:], &cl.out)
	_flush(cl)
	ack := make([dynamic]u8, context.temp_allocator)
	wire.encode_ack(f.seq, &ack)
	_ = ipc.client_stream_send(&cl.link, cl.channel, proto.MSG_V_FRAME_ACK, ack[:])
}

// _flush writes what is due to the host terminal, all of it.
@(private)
_flush :: proc(cl: ^Client) {
	for at := 0; at < len(cl.out); {
		rest := cl.out[at:]
		n := posix.write(cl.out_fd, raw_data(rest), len(rest))
		if n < 0 && posix.errno() == .EINTR do continue
		if n <= 0 do break
		at += int(n)
	}
	clear(&cl.out)
}
