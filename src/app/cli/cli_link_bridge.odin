package cli

// A narrowed session link carried over this process's stdin and stdout:
// termd bridge-stream, termbridge's inbound streams.

import "core:c"
import "core:sys/posix"
import proto "../../../packages/session_wire"
import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"
import wait "../../../packages/wait"

// Link_Conn owns the blocking socket released from ipc.client_release.
Link_Conn :: struct {
	_fd: posix.FD,
}

link_close :: proc(c: ^Link_Conn) {
	if c == nil || c._fd < 0 do return
	posix.close(c._fd)
	c._fd = -1
}

// link_narrow: a session link past HELLO, narrowed by one NARROW, as a
// blocking connection; the core is started for it when none runs. The released
// fd blocks, the core's end keeps its flags.
link_narrow :: proc(m: proto.Narrow_Request) -> (res: Link_Conn, err: plat_ipc.Error) {
	res._fd = -1
	conn: plat_ipc.Client
	err = rt.session_open(&conn, .Cli, true)
	if err.kind != .None do return res, err
	b: [4096]u8
	w := codec.wire_writer(b[:])
	proto.enc_narrow(&w, m)
	if !w.ok {
		plat_ipc.client_close(&conn)
		return res, {kind = .Bad_Reply, reason = "narrow contract exceeds wire buffer"}
	}
	if _, err = plat_ipc.client_call(&conn, proto.MSG_NARROW, codec.wire_bytes_written(&w)); err.kind != .None {
		plat_ipc.client_close(&conn)
		return res, err
	}
	out, rel_err := plat_ipc.client_release(&conn)
	if rel_err.kind != .None {
		plat_ipc.client_close(&conn)
		return res, rel_err
	}
	_ = posix.fcntl(out, .SETFL, posix.fcntl(out, .GETFL) & ~c.int(posix.O_NONBLOCK))
	return {_fd = out}, {}
}

@(private = "file")
_LINK_FD_OPS := wait.Source_Ops{
	os_handle = proc "contextless" (raw: uintptr) -> uintptr { return raw },
}

@(private = "file")
_Bridge_Flag :: struct {
	watch: wait.Watch,
	ready: bool,
}

@(private = "file")
_on_bridge_ready :: proc(user: rawptr, ev: wait.Event, _: wait.Ended_Reason) {
	f := (^_Bridge_Flag)(user)
	f.ready = true
	if ev == .Ended do f.watch = 0
}

// link_bridge copies stdin to the link and the link to stdout until one ends.
link_bridge :: proc(link: Link_Conn) {
	if link._fd < 0 do return
	set: wait.Poll_Set
	if wait.init(&set, 2) != .None do return
	defer wait.destroy(&set)

	in_s := wait.std_stream(.In)
	out_s := wait.std_stream(.Out)
	in_src := wait.stream_wait_source(in_s)
	link_src := wait.source_make(&_LINK_FD_OPS, uintptr(link._fd) + 1)

	in_f, link_f: _Bridge_Flag
	buf: [64 * 1024]u8

	for {
		if in_f.watch == 0 {
			w, err := wait.watch(&set, in_src, _on_bridge_ready, &in_f, {.Readable})
			if err != .None do return
			in_f.watch = w
		}
		if link_f.watch == 0 {
			w, err := wait.watch(&set, link_src, _on_bridge_ready, &link_f, {.Readable})
			if err != .None do return
			link_f.watch = w
		}

		in_f.ready, link_f.ready = false, false
		wait.wait(&set, -1)

		if in_f.ready {
			n, eof, wb, err := wait.stream_read(in_s, buf[:])
			if eof || err != .None do return
			if !wb && n > 0 && !_fd_write_all(link._fd, buf[:n]) do return
		}
		if link_f.ready {
			n, eof := _fd_read(link._fd, buf[:])
			if eof do return
			if n > 0 && wait.stream_write_all(out_s, buf[:n]) != .None do return
		}
	}
}

@(private = "file")
_fd_read :: proc(fd: posix.FD, buf: []u8) -> (n: int, eof: bool) {
	for {
		r := posix.read(fd, raw_data(buf), uint(len(buf)))
		if r > 0 do return int(r), false
		if r < 0 && posix.errno() == .EINTR do continue
		return 0, true
	}
}

@(private = "file")
_fd_write_all :: proc(fd: posix.FD, b: []u8) -> bool {
	for off := 0; off < len(b); {
		n := posix.write(fd, raw_data(b[off:]), uint(len(b)) - uint(off))
		if n < 0 && posix.errno() == .EINTR do continue
		if n <= 0 do return false
		off += int(n)
	}
	return true
}
