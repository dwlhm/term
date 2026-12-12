package cli

// A narrowed session link carried over this process's stdin and stdout:
// what termd bridge-stream (termbridge's inbound streams) and the SSH form
// of termctl guest share.

import "core:c"
import "core:fmt"
import "core:sys/posix"
import proto "../../../packages/session_wire"
import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"

STDIO_PREAMBLE_VERSION :: 1

// link_narrow: a session link past HELLO, narrowed by one NARROW, as a
// blocking fd (termd bridge-stream, the SSH termctl guest); start: the core
// may be started for it. The released fd blocks, the core's end keeps its flags.
link_narrow :: proc(m: proto.Narrow_Request, start: bool) -> (fd: posix.FD, err: plat_ipc.Error) {
	conn: plat_ipc.Client
	err = rt.session_open(&conn, .Cli, start)
	if err.kind != .None do return -1, err
	b: [4096]u8
	w := codec.wire_writer(b[:])
	proto.enc_narrow(&w, m)
	if _, err = plat_ipc.client_call(&conn, proto.MSG_NARROW, codec.wire_bytes_written(&w)); err.kind != .None {
		plat_ipc.client_close(&conn)
		return -1, err
	}
	out, rel_err := plat_ipc.client_release(&conn)
	if rel_err.kind != .None {
		plat_ipc.client_close(&conn)
		return -1, rel_err
	}
	_ = posix.fcntl(out, .SETFL, posix.fcntl(out, .GETFL) & ~c.int(posix.O_NONBLOCK))
	return out, {}
}

// stdio_preamble: the line the SSH termctl guest writes before the link.
stdio_preamble :: proc(c: proto.Contract) -> string {
	v := proto.SESSION_VERSION
	return fmt.tprintf("term-stdio %d %d.%d.%d %s\n", STDIO_PREAMBLE_VERSION, v.major, v.minor, v.patch, "observe" if c.act.omitted else "control")
}

// link_bridge copies stdin to the link and the link to stdout until one ends.
link_bridge :: proc(link: posix.FD) {
	buf: [64 * 1024]u8
	for {
		fds := [2]posix.pollfd{{fd = 0, events = {.IN}}, {fd = link, events = {.IN}}}
		if posix.poll(raw_data(fds[:]), 2, -1) < 0 {
			if posix.errno() == .EINTR do continue
			return
		}
		for f, i in fds {
			if f.revents & {.IN, .HUP, .ERR} == {} do continue
			src, dst := posix.FD(0), link
			if i == 1 do src, dst = link, posix.FD(1)
			n := posix.read(src, raw_data(buf[:]), len(buf))
			if n < 0 && posix.errno() == .EINTR do continue
			if n <= 0 || !link_write_all(dst, buf[:n]) do return
		}
	}
}

link_write_all :: proc(fd: posix.FD, b: []u8) -> bool {
	for off := 0; off < len(b); {
		n := posix.write(fd, raw_data(b[off:]), uint(len(b)) - uint(off))
		if n < 0 && posix.errno() == .EINTR do continue
		if n <= 0 do return false
		off += int(n)
	}
	return true
}
