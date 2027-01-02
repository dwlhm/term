package feature_session_core

// In-band OSC 8402 auto-bridge integration for `term-core` sessions
// (docs/PROTOCOL.md, docs/PEER_SPEC.md §5).
//
// `term-core` is strictly passive on PTY stdin until it observes a valid
// `OSC 8402 ; 1 ; A ; x25519:<pubkey>` from PTY stdout matching a pinned peer
// in `$XDG_CONFIG_HOME/term/bridge/peers/<name>.pub` (StrictModes 0600).
// At most one `term-bridge` child lives per session, with a 5 s cooldown after
// failed/aborted handshakes to resist spoofed ANNOUNCE floods.

import libc "core:c"
import "core:sys/posix"
import proto "../../../packages/session_wire"
import vt_ext "../../../packages/vt/extension"
import wait "../../../packages/wait"
import rt "../session_runtime"

@(private = "file")
_BRIDGE_FD_OPS := wait.Source_Ops{
	os_handle = proc "contextless" (raw: uintptr) -> uintptr { return raw },
}

@(private = "file")
_bridge_fd_source :: proc "contextless" (fd: posix.FD) -> wait.Source {
	if fd < 0 do return {}
	return wait.source_make(&_BRIDGE_FD_OPS, uintptr(fd) + 1)
}

CORE_BRIDGE_COOLDOWN_NS  :: 5 * 1_000_000_000 // 5 s after failed/ended bridge
CORE_BRIDGE_MISS_NS      :: 200 * 1_000_000   // 200 ms throttle on unpinned ANNOUNCE
CORE_BRIDGE_REAP_POLL_NS :: 20 * 1_000_000    // 20 ms non-blocking reap cadence
CORE_BRIDGE_WRITE_MAX    :: 64 * 1024         // bounded stdin queue to term-bridge

Core_Bridge_Reap :: struct {
	used:         bool,
	pid:          posix.pid_t,
	sigterm_at:   i64,
	sigkill_at:   i64,
	sigterm_sent: bool,
}

Core_Bridge :: struct {
	proc_:             rt.Bridge_Proc,
	out_watch:         wait.Watch,
	out_watched:       bool,
	in_watch:          wait.Watch,
	in_watched:        bool,
	in_buf:            [CORE_BRIDGE_WRITE_MAX]u8,
	in_len:            int,
	cooldown_until_ns: i64,
}

// core_bridge_attach_vt registers the OSC 8402 handler on s's Terminal.
core_bridge_attach_vt :: proc(s: ^Core_Session) {
	if s == nil || s.sess == nil do return
	_ = vt_ext.registry_register_osc(&s.sess.term.extensions, vt_ext.OSC_BRIDGE, _on_osc_bridge, &s.link)
}

// core_bridge_stop unregisters watches, closes pipes (triggering EOF), and
// schedules non-blocking reap/escalation so the core event loop never sleeps.
core_bridge_stop :: proc(c: ^Core, s: ^Core_Session, apply_cooldown: bool) {
	if c == nil || s == nil do return
	b := &s.bridge
	if b.out_watched {
		wait.unwatch(&c.set, b.out_watch)
		b.out_watched = false
	}
	if b.in_watched {
		wait.unwatch(&c.set, b.in_watch)
		b.in_watched = false
	}
	b.in_len = 0
	if b.proc_.active {
		if pid := rt.bridge_proc_detach_for_reap(&b.proc_); pid > 0 {
			_core_bridge_enqueue_reap(c, pid)
		}
	}
	if apply_cooldown {
		b.cooldown_until_ns = c.clock.mono_ns + CORE_BRIDGE_COOLDOWN_NS
	}
}

@(private = "file")
_core_bridge_enqueue_reap :: proc(c: ^Core, pid: posix.pid_t) {
	now := c.clock.mono_ns
	stop_ns := i64(rt.BRIDGE_STOP_MS) * 1_000_000
	for &slot in c.bridge_reap {
		if !slot.used {
			slot = {
				used         = true,
				pid          = pid,
				sigterm_at   = now + stop_ns,
				sigkill_at   = now + stop_ns * 2,
				sigterm_sent = false,
			}
			return
		}
	}
	// All reap slots busy (unreachable in normal operation): escalate cleanly.
	rt.bridge_pid_stop_blocking(pid)
}

// core_bridge_reap_due polls detached `term-bridge` children without blocking,
// escalating to SIGTERM and SIGKILL only once their deadlines expire.
core_bridge_reap_due :: proc(c: ^Core, now_ns: i64) {
	for &slot in c.bridge_reap {
		if !slot.used do continue
		status: libc.int
		if posix.waitpid(slot.pid, &status, {.NOHANG}) != 0 {
			slot.used = false
			continue
		}
		if !slot.sigterm_sent && now_ns >= slot.sigterm_at {
			_ = posix.kill(slot.pid, .SIGTERM)
			slot.sigterm_sent = true
		} else if now_ns >= slot.sigkill_at {
			_ = posix.kill(slot.pid, .SIGKILL)
			for posix.waitpid(slot.pid, &status, {}) == -1 && posix.errno() == .EINTR {}
			slot.used = false
		}
	}
}

// core_bridge_next_due returns the next reap wake deadline, or -1 if idle.
core_bridge_next_due :: proc(c: ^Core) -> i64 {
	for &slot in c.bridge_reap {
		if slot.used do return c.clock.mono_ns + CORE_BRIDGE_REAP_POLL_NS
	}
	return -1
}

// core_bridge_reap_all_blocking ensures no detached `term-bridge` survives core exit.
core_bridge_reap_all_blocking :: proc(c: ^Core) {
	for &slot in c.bridge_reap {
		if !slot.used do continue
		rt.bridge_pid_stop_blocking(slot.pid)
		slot.used = false
	}
}

@(private = "file")
_on_osc_bridge :: proc(user_data: rawptr, osc_id: int, payload: string, _: rawptr, _: string) -> bool {
	if user_data == nil || osc_id != vt_ext.OSC_BRIDGE do return false
	l := (^Core_Link)(user_data)
	s := core_session_find(l.core, l.id)
	if s == nil do return true // always consume OSC 8402 so nothing leaks to screen
	c := l.core
	b := &s.bridge

	if !b.proc_.active {
		pubkey, ok := rt.bridge_parse_announce(payload)
		if !ok do return true
		if c.clock.mono_ns < b.cooldown_until_ns do return true
		peer_buf: [64]u8
		peer, found := rt.bridge_find_peer_by_key(pubkey, peer_buf[:])
		if !found {
			b.cooldown_until_ns = c.clock.mono_ns + CORE_BRIDGE_MISS_NS
			return true
		}
		own_key, own_ok := _core_own_pubkey(c)
		if !own_ok {
			b.cooldown_until_ns = c.clock.mono_ns + CORE_BRIDGE_COOLDOWN_NS
			return true
		}
		if !rt.bridge_proc_start(&b.proc_, .Dialer, peer) {
			b.cooldown_until_ns = c.clock.mono_ns + CORE_BRIDGE_COOLDOWN_NS
			return true
		}
		if w, werr := wait.watch(&c.set, _bridge_fd_source(b.proc_.out_fd), _on_bridge_out, &s.link, {.Readable}); werr == .None {
			b.out_watch = w
			b.out_watched = true
		} else {
			core_bridge_stop(c, s, true)
			return true
		}
		if w, werr := wait.watch(&c.set, _bridge_fd_source(b.proc_.in_fd), _on_bridge_in, &s.link, {}); werr == .None {
			b.in_watch = w
			b.in_watched = true
		} else {
			core_bridge_stop(c, s, true)
			return true
		}
		// Reply with our own ANNOUNCE so the remote client_vt can match our pin
		// and spawn its acceptor `term-bridge osc` before Noise msg 1 arrives.
		ann_buf: [128]u8
		if ann := rt.bridge_format_announce(ann_buf[:], own_key); len(ann) > 0 {
			core_holder_send(c, s.holder, proto.MSG_INPUT, s.id, ann)
		}
		return true
	}

	// Active bridge: forward raw OSC 8402 sequence to term-bridge stdin.
	osc_buf: [rt.BRIDGE_OSC_MAX]u8
	frame := rt.bridge_format_osc(osc_buf[:], payload)
	if len(frame) == 0 do return true
	_bridge_write_stdin(c, s, frame)
	return true
}

@(private = "file")
_core_own_pubkey :: proc(c: ^Core) -> (string, bool) {
	if c.own_key_len > 0 {
		return string(c.own_key_buf[:c.own_key_len]), true
	}
	key, ok := rt.bridge_own_pubkey(c.own_key_buf[:])
	if !ok do return "", false
	c.own_key_len = len(key)
	return key, true
}

@(private = "file")
_bridge_write_stdin :: proc(c: ^Core, s: ^Core_Session, data: []u8) {
	b := &s.bridge
	if !b.proc_.active || b.proc_.in_fd < 0 || len(data) == 0 do return
	rest := data
	if b.in_len == 0 {
		for len(rest) > 0 {
			n := posix.write(b.proc_.in_fd, raw_data(rest), uint(len(rest)))
			if n > 0 {
				rest = rest[n:]
				continue
			}
			if n < 0 && posix.errno() == .EINTR do continue
			if n < 0 && (posix.errno() == .EAGAIN || posix.errno() == .EWOULDBLOCK) do break
			core_bridge_stop(c, s, true)
			return
		}
	}
	if len(rest) == 0 do return
	// Overflow: never silently drop an encrypted OSC frame (would desync Noise AEAD nonce).
	if b.in_len + len(rest) > len(b.in_buf) {
		core_bridge_stop(c, s, true)
		return
	}
	copy(b.in_buf[b.in_len:], rest)
	b.in_len += len(rest)
	if b.in_watched {
		wait.set_want(&c.set, b.in_watch, {.Writable})
	}
}

@(private = "file")
_on_bridge_in :: proc(user: rawptr, ev: wait.Event, _: wait.Ended_Reason) {
	l := (^Core_Link)(user)
	s := core_session_find(l.core, l.id)
	if s == nil || !s.bridge.proc_.active do return
	c := l.core
	b := &s.bridge
	if ev == .Ended {
		b.in_watched = false
		core_bridge_stop(c, s, true)
		return
	}
	for b.in_len > 0 {
		n := posix.write(b.proc_.in_fd, raw_data(b.in_buf[:b.in_len]), uint(b.in_len))
		if n > 0 {
			rem := b.in_len - int(n)
			if rem > 0 do copy(b.in_buf[:rem], b.in_buf[n:b.in_len])
			b.in_len = rem
			continue
		}
		if n < 0 && posix.errno() == .EINTR do continue
		if n < 0 && (posix.errno() == .EAGAIN || posix.errno() == .EWOULDBLOCK) do break
		core_bridge_stop(c, s, true)
		return
	}
	if b.in_len == 0 && b.in_watched {
		wait.set_want(&c.set, b.in_watch, {})
	}
}

@(private = "file")
_on_bridge_out :: proc(user: rawptr, ev: wait.Event, _: wait.Ended_Reason) {
	l := (^Core_Link)(user)
	s := core_session_find(l.core, l.id)
	if s == nil || !s.bridge.proc_.active do return
	c := l.core
	b := &s.bridge
	buf: [16 * 1024]u8
	for {
		room := core_input_room(c, s)
		if room <= 0 do break
		want := min(len(buf), room)
		n := posix.read(b.proc_.out_fd, raw_data(buf[:]), uint(want))
		if n > 0 {
			core_holder_send(c, s.holder, proto.MSG_INPUT, s.id, buf[:n])
			continue
		}
		if n < 0 && posix.errno() == .EINTR do continue
		if n < 0 && (posix.errno() == .EAGAIN || posix.errno() == .EWOULDBLOCK) do break
		// EOF or pipe error: term-bridge exited (peer rm, timeout, handshake fail).
		core_bridge_stop(c, s, true)
		return
	}
	if ev == .Ended {
		b.out_watched = false
		core_bridge_stop(c, s, true)
	}
}
