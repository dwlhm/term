package cli

// `termctl lease [id] [--pass] [--json]`: hold a session's input lease in the
// foreground, streaming Lease_Event lines until SIGINT/SIGTERM, stdin EOF, or
// a terminal lease event (takeover/exited/removed).

import "base:intrinsics"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"
import api "../../features/session_api"
import proto "../../../packages/session_wire"
import plat_ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"

Cli_Lease_Options :: struct {
	id:      u32,
	ref:     string,
	pass:    bool,
	as_json: bool,
	err_msg: string,
}

@(private = "file")
Lease_Event_Json :: struct {
	session:   u32,
	kind:      string,
	interrupt: bool,
	held:      u32,
	exit_code: i32,
	bytes:     string,
}

@(private = "file")
_lease_stop: b32

@(private = "file")
_on_lease_signal :: proc "c" (_: posix.Signal) {
	intrinsics.atomic_store(&_lease_stop, true)
}

@(private = "file")
_lease_install_signals :: proc() {
	intrinsics.atomic_store(&_lease_stop, false)
	act := posix.sigaction_t{sa_handler = _on_lease_signal}
	posix.sigemptyset(&act.sa_mask)
	posix.sigaction(.SIGINT, &act, nil)
	posix.sigaction(.SIGTERM, &act, nil)
}

app_cli_parse_lease :: proc(ref: string, args: []string) -> (opts: Cli_Lease_Options, ok: bool) {
	if len(ref) == 0 {
		opts.err_msg = "usage: termctl <id|name|.> lease [--pass] [--json]"
		return opts, false
	}
	if ref == "." {
		self_id, inside := app_agent_self_id()
		if !inside {
			opts.err_msg = "termctl: '.' requires $TERM_SESSION_ID (not inside a term session)"
			return opts, false
		}
		opts.id = self_id
	} else {
		opts.ref = ref
		if v, id_ok := api.api_parse_id(ref); id_ok do opts.id = v
	}
	for i := 0; i < len(args); i += 1 {
		a := args[i]
		if strings.has_prefix(a, "-") {
			if !_parse_lease_flag(args, &i, &opts) do return opts, false
		} else {
			opts.err_msg = fmt.tprintf("unexpected argument: %s", a)
			return opts, false
		}
	}
	return opts, true
}

@(private = "file")
_parse_lease_flag :: proc(args: []string, i: ^int, opts: ^Cli_Lease_Options) -> bool {
	a := args[i^]
	switch {
	case a == "--pass": opts.pass = true
	case a == "--json": opts.as_json = true
	case a == "--output" || strings.has_prefix(a, "--output="):
		val := a[len("--output="):] if strings.has_prefix(a, "--output=") else ""
		if a == "--output" {
			if i^ + 1 >= len(args) {
				opts.err_msg = "--output takes text or json"
				return false
			}
			i^ += 1
			val = args[i^]
		}
		if val != "json" && val != "text" {
			opts.err_msg = "--output takes text or json"
			return false
		}
		opts.as_json = val == "json"
	case a == "--release":
		opts.err_msg = "--release is not supported: a lease belongs to the holding connection"
		return false
	case:
		opts.err_msg = fmt.tprintf("unknown option: %s", a)
		return false
	}
	return true
}

app_cli_session_lease :: proc(ref: string, args: []string) -> int {
	opts, ok := app_cli_parse_lease(ref, args)
	if !ok {
		fmt.eprintln(opts.err_msg)
		return EXIT_USAGE
	}

	c: plat_ipc.Client
	if err := api.api_open(&c, false); err.kind != .None {
		return _lease_fail_exit(err)
	}
	defer plat_ipc.client_close(&c)

	if len(opts.ref) > 0 {
		id, rerr := app_session_ref(&c, opts.ref)
		if rerr.code != EXIT_OK do return app_session_ref_fail(rerr)
		opts.id = id
	}
	owner := fmt.tprintf("termctl:%d", os.get_pid())
	if err := api.api_lease(&c, opts.id, owner); err.kind != .None {
		return _lease_fail_exit(err)
	}
	if opts.pass {
		if err := api.api_lease_mode(&c, opts.id, true); err.kind != .None {
			_ = api.api_lease_release(&c, opts.id, false, 2 * time.Second)
			return _lease_fail_exit(err)
		}
	}

	_lease_install_signals()
	ended_by_core, code := _lease_event_loop(&c, opts)
	if !ended_by_core && code == EXIT_OK {
		_ = api.api_lease_release(&c, opts.id, true, 2 * time.Second)
	}
	return code
}

@(private = "file")
_lease_stdin_watchable :: proc() -> bool {
	if posix.isatty(0) do return true
	st: posix.stat_t
	if posix.fstat(0, &st) != .OK do return false
	return posix.S_ISFIFO(st.st_mode) || posix.S_ISSOCK(st.st_mode)
}

@(private = "file")
_lease_event_loop :: proc(c: ^plat_ipc.Client, opts: Cli_Lease_Options) -> (ended_by_core: bool, code: int) {
	watch_stdin := _lease_stdin_watchable()
	for !intrinsics.atomic_load(&_lease_stop) {
		pfd, due, ok := plat_ipc.client_pollfd(c)
		if !ok do return false, EXIT_USAGE
		if _lease_poll_step(pfd, due, watch_stdin) do return false, EXIT_OK
		if intrinsics.atomic_load(&_lease_stop) do return false, EXIT_OK
		done, ended, dcode := _lease_drain(c, opts)
		if done do return ended, dcode
	}
	return false, EXIT_OK
}

@(private = "file")
_lease_poll_step :: proc(pfd: posix.pollfd, due: time.Tick, watch_stdin: bool) -> (stdin_eof: bool) {
	timeout_ms: i32 = 200
	if due._nsec > 0 {
		rem := (due._nsec - time.tick_now()._nsec) / 1_000_000
		timeout_ms = i32(clamp(rem, 1, 200))
	}
	pfds: [2]posix.pollfd = {0 = pfd, 1 = {fd = 0, events = {.IN}}}
	nfds: posix.nfds_t = 2 if watch_stdin else 1
	n := posix.poll(&pfds[0], nfds, timeout_ms)
	if n <= 0 || !watch_stdin || pfds[1].revents == {} do return false
	buf: [256]u8
	got := posix.read(0, &buf[0], len(buf))
	return got == 0 || (got < 0 && posix.errno() != .EAGAIN && posix.errno() != .EINTR)
}

@(private = "file")
_lease_drain :: proc(c: ^plat_ipc.Client, opts: Cli_Lease_Options) -> (done, ended_by_core: bool, code: int) {
	for {
		ev, err := plat_ipc.client_poll(c, plat_ipc.NO_WAIT)
		#partial switch err.kind {
		case .Timeout:     return false, false, EXIT_OK
		case .Interrupted: return true, false, EXIT_OK
		case .None:
		case:              return true, true, _lease_fail_exit(err)
		}
		notice, is_notice := ev.(plat_ipc.Notice)
		if !is_notice || notice.kind != proto.MSG_LEASE_EVENT do continue
		r := codec.wire_reader(notice.body)
		lev := proto.dec_lease_event(&r)
		if !r.ok || lev.id != opts.id do continue
		_lease_print_event(lev, opts.as_json)
		if lev.kind != .Human do return true, true, EXIT_OK
	}
}

@(private = "file")
_lease_print_event :: proc(ev: proto.Lease_Event, as_json: bool) {
	names := [proto.Lease_Event_Kind]string{
		.Human = "human", .Takeover = "takeover", .Exited = "exited", .Removed = "removed",
	}
	if as_json {
		out := Lease_Event_Json{ev.id, names[ev.kind], ev.interrupt, ev.held, ev.exit_code, ev.bytes}
		if b, err := json.marshal(out, allocator = context.temp_allocator); err == nil {
			fmt.println(string(b))
		}
		return
	}
	switch ev.kind {
	case .Human:
		if ev.interrupt do fmt.printfln("human interrupt held=%d bytes=%q", ev.held, ev.bytes)
		else do fmt.printfln("human held=%d bytes=%q", ev.held, ev.bytes)
	case .Takeover: fmt.println("takeover")
	case .Exited:   fmt.printfln("exited code=%d", ev.exit_code)
	case .Removed:  fmt.println("removed")
	}
}

@(private = "file")
_lease_fail_exit :: proc(err: plat_ipc.Error) -> int {
	return _act_cli_fail_exit(err, "")
}
