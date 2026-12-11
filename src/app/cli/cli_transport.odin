package cli

// `term transport stdio`: a session link over this process's stdin and
// stdout, for any byte pipe that reaches this machine (an ssh forced
// command, docker exec, …). The link is narrowed to the grant and principal
// given here (who runs this command decides them, e.g. per key in
// authorized_keys), then a one-line preamble
// "term-stdio 1 <link version> <observe|control>\n" goes out and the bytes
// are carried both ways as they are: the session link past HELLO.

import "core:c"
import "core:fmt"
import "core:sys/posix"
import "core:time"
import decimal "../../../packages/decimal"
import proto "../../../packages/session_wire"
import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"

TRANSPORT_USAGE :: "usage: term transport stdio --principal <name> [--mode observe|control] [--create] [--session <id>]… [--expires <seconds>]"
STDIO_PREAMBLE_VERSION :: 1

app_cli_transport :: proc(args: []string) -> int {
	if len(args) > 0 && (args[0] == "--help" || args[0] == "-h") {
		fmt.println(TRANSPORT_USAGE)
		fmt.println("  stdio   a session link on stdin/stdout, narrowed to this grant and principal")
		fmt.println("          (ssh: command=\"term transport stdio --principal ssh:laptop --mode control\" in authorized_keys)")
		return EXIT_OK
	}
	if len(args) > 0 && args[0] == "stdio" do return _transport_stdio(args[1:])
	fmt.eprintln(TRANSPORT_USAGE)
	return EXIT_ERROR
}

@(private = "file")
_transport_stdio :: proc(args: []string) -> int {
	scratch: proto.Contract_Scratch
	m, ok := _stdio_grant(args, &scratch)
	if !ok {
		fmt.eprintln(TRANSPORT_USAGE)
		return EXIT_ERROR
	}
	fd, err := transport_narrow(m, true)
	if err.kind != .None {
		code := app_fail(err)
		return EXIT_REJECTED if err.kind == .Failed && err.code == u8(proto.Fail_Code.Forbidden) else code
	}
	defer posix.close(fd)
	if !transport_write_all(1, transmute([]u8)transport_preamble(m.contract)) do return EXIT_ERROR
	transport_bridge(fd)
	return EXIT_OK
}

// transport_narrow: one NARROW for both stdio bridges; start is true only for
// the outbound bridge. The released fd blocks, the core's end keeps its flags.
transport_narrow :: proc(m: proto.Narrow_Request, start: bool) -> (fd: posix.FD, err: plat_ipc.Error) {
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

transport_preamble :: proc(c: proto.Contract) -> string {
	v := proto.SESSION_VERSION
	return fmt.tprintf("term-stdio %d %d.%d.%d %s\n", STDIO_PREAMBLE_VERSION, v.major, v.minor, v.patch, "observe" if c.act.omitted else "control")
}

// _stdio_grant: the NARROW the flags ask for (all sessions unless --session).
@(private = "file")
_stdio_grant :: proc(args: []string, scratch: ^proto.Contract_Scratch) -> (m: proto.Narrow_Request, ok: bool) {
	sessions := make([dynamic]u32, context.temp_allocator)
	control, create: bool
	expires: time.Duration
	for i := 0; i < len(args); i += 1 {
		valued := args[i] == "--principal" || args[i] == "--mode" || args[i] == "--session" || args[i] == "--expires"
		if valued && i + 1 >= len(args) do return m, false
		switch args[i] {
		case "--principal": m.principal = args[i + 1]
		case "--create":    create = true
		case "--mode":
			if args[i + 1] != "observe" && args[i + 1] != "control" do return m, false
			control = args[i + 1] == "control"
		case "--session":
			id, is := decimal.parse_u32(args[i + 1])
			if !is || id == 0 || len(sessions) == proto.NARROW_MAX_SESSIONS do return m, false
			append(&sessions, id)
		case "--expires":
			secs, is := decimal.parse_u32(args[i + 1]) // u32 seconds: the Duration cannot overflow
			if !is || secs == 0 do return m, false
			expires = time.Duration(secs) * time.Second
		case: return m, false
		}
		if valued do i += 1
	}
	m.contract = proto.narrow_contract(control, create, len(sessions) == 0, sessions[:], expires, m.principal != "", scratch)
	return m, m.principal != ""
}

// transport_bridge copies stdin to the link and the link to stdout until one ends.
transport_bridge :: proc(link: posix.FD) {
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
			if n <= 0 || !transport_write_all(dst, buf[:n]) do return
		}
	}
}

transport_write_all :: proc(fd: posix.FD, b: []u8) -> bool {
	for off := 0; off < len(b); {
		n := posix.write(fd, raw_data(b[off:]), uint(len(b)) - uint(off))
		if n < 0 && posix.errno() == .EINTR do continue
		if n <= 0 do return false
		off += int(n)
	}
	return true
}
