package feature_client_vt

// `termctl attach <id>`: a session of Term shown in the terminal
// this runs in (SSH, a tmux pane, any terminal) through the VT encoding of
// the model (state_sync/vt). Thin on purpose (spec 2, S8): no parser, no
// history; what is typed goes to the core as raw input, which the core
// sanitizes for the program's modes (D7, SS26). Enter then `~.` detaches.

import "core:mem/virtual"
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
	link:               ipc.Client,
	channel:            u32,
	set:                wait.Poll_Set,
	link_w:             wait.Watch,
	in_w:               wait.Watch,
	bridge_out_w:       wait.Watch,
	bridge_in_w:        wait.Watch,
	link_ready:         bool,
	in_ready:           bool,
	bridge_out_ready:   bool,
	bridge_in_ready:    bool,
	in_s:               wait.Stream, // owned CLOEXEC dup of host terminal input
	out_s:              wait.Stream, // borrowed host terminal output
	tty_dev:            pty.Tty,
	tty:                pty.Tty_Saved,
	size:               proto.Size_Msg,
	mirror:             ss.Screen_Mirror,
	v:                  vt.Vt,
	stream:             [dynamic]u8, // DATA not yet a whole message
	msg:                [dynamic]u8,
	out:                [dynamic]u8,
	events:             [dynamic]ss.Event,
	arena:              virtual.Arena, // one decoded frame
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
	No_Terminal,   // in_s is not a terminal: nothing was opened
	Not_Served,    // the core serves no state sync
	Open_Failed,   // the link or the attach failed (err says why)
}

// client_vt_run shows session id until it ends or the person detaches; the
// terminal is given back before it returns. err is set for .Open_Failed.
client_vt_run :: proc(id: u32, in_s, out_s: wait.Stream) -> (end: End, err: ipc.Error) {
	if !wait.stream_is_tty(in_s) do return .No_Terminal, {}
	cl := new(Client)
	defer free(cl)
	dup_in, derr := wait.stream_dup(in_s)
	if derr != .None do return .No_Terminal, {}
	cl.in_s, cl.out_s = dup_in, out_s
	defer wait.stream_close(&cl.in_s)
	defer _close(cl)
	if wait.init(&cl.set, 8) != .None do return .Open_Failed, {kind = .Failed, reason = "cannot create poll set"}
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
	_bridge_stop(cl)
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

@(private = "file")
_on_link_ready :: proc(user: rawptr, ev: wait.Event, _: wait.Ended_Reason) {
	cl := (^Client)(user)
	cl.link_ready = true
	if ev == .Ended do cl.link_w = 0
}

@(private = "file")
_on_in_ready :: proc(user: rawptr, ev: wait.Event, _: wait.Ended_Reason) {
	cl := (^Client)(user)
	cl.in_ready = true
	if ev == .Ended do cl.in_w = 0
}

@(private = "file")
_on_bridge_out_ready :: proc(user: rawptr, ev: wait.Event, _: wait.Ended_Reason) {
	cl := (^Client)(user)
	cl.bridge_out_ready = true
	if ev == .Ended do cl.bridge_out_w = 0
}

@(private = "file")
_on_bridge_in_ready :: proc(user: rawptr, ev: wait.Event, _: wait.Ended_Reason) {
	cl := (^Client)(user)
	cl.bridge_in_ready = true
	if ev == .Ended do cl.bridge_in_w = 0
}

// _step waits for the core, keyboard/OSC stdin, or the local term-bridge helper.
@(private = "file")
_step :: proc(cl: ^Client) {
	src, want, core_due, ok := ipc.client_wait_source(&cl.link)
	if !ok {
		cl.end = .Core_Gone
		return
	}
	if cl.link_w == 0 {
		w, werr := wait.watch(&cl.set, src, _on_link_ready, cl, want)
		if werr != .None {
			cl.end = .Core_Gone
			return
		}
		cl.link_w = w
	} else {
		wait.set_want(&cl.set, cl.link_w, want)
	}
	if cl.in_w == 0 && wait.stream_valid(cl.in_s) {
		if w, werr := wait.watch(&cl.set, wait.stream_wait_source(cl.in_s), _on_in_ready, cl, {.Readable}); werr == .None {
			cl.in_w = w
		}
	}
	if cl.bridge.active {
		if cl.bridge_out_w == 0 {
			if bsrc := rt.bridge_proc_out_source(&cl.bridge); wait.source_valid(bsrc) {
				if w, werr := wait.watch(&cl.set, bsrc, _on_bridge_out_ready, cl, {.Readable}); werr == .None {
					cl.bridge_out_w = w
				}
			}
		}
		in_want := wait.Want{.Writable} if cl.bridge_in_len > 0 else wait.Want{}
		if cl.bridge_in_w == 0 {
			if bsrc := rt.bridge_proc_in_source(&cl.bridge); wait.source_valid(bsrc) {
				if w, werr := wait.watch(&cl.set, bsrc, _on_bridge_in_ready, cl, in_want); werr == .None {
					cl.bridge_in_w = w
				}
			}
		} else {
			wait.set_want(&cl.set, cl.bridge_in_w, in_want)
		}
	}

	now_ns := time.tick_now()._nsec
	round_due := now_ns + 100 * 1_000_000
	if core_due > 0 do round_due = min(round_due, core_due)
	if cl.osc.esc_pending {
		round_due = min(round_due, cl.esc_deadline_ns)
	}

	cl.link_ready, cl.in_ready, cl.bridge_out_ready, cl.bridge_in_ready = false, false, false, false
	wait.wait(&cl.set, round_due)

	if cl.osc.esc_pending && time.tick_now()._nsec >= cl.esc_deadline_ns {
		_flush_pending_esc(cl)
	}
	if cl.in_ready do _on_keys(cl)
	if cl.bridge_out_ready do _bridge_read_out(cl)
	if cl.bridge_in_ready do _bridge_flush_in(cl)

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
	_ = wait.stream_write_all(cl.out_s, cl.out[:])
	clear(&cl.out)
}
