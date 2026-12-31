package cli

// CLI handler for `termctl cancel <id|name> [-t sec]` (spec 4.7, C1–C9).

import "core:fmt"
import "core:time"
import decimal "../../../packages/decimal"
import api "../../features/session_api"
import proto "../../../packages/session_wire"
import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"

// CANCEL_EXIT_STILL_RUNNING: the command outlived SIGINT and the wait.
CANCEL_EXIT_STILL_RUNNING :: 6

app_cli_session_cancel :: proc(id: u32, args: []string) -> int {
	timeout_sec, ok := _cancel_parse_args(args)
	if !ok do return EXIT_USAGE

	c: plat_ipc.Client
	if err := rt.session_open(&c, .Cli, false); err.kind != .None {
		return _cancel_fail_exit(err, id)
	}
	defer plat_ipc.client_close(&c)

	snap, code, snap_ok := _cancel_snapshot(&c, id)
	if !snap_ok do return code

	stop_code, should_stop := _cancel_check_preconditions(id, snap)
	if should_stop do return stop_code

	return _cancel_loop(&c, id, timeout_sec)
}

_cancel_parse_args :: proc(args: []string) -> (timeout_sec: int, ok: bool) {
	timeout_sec = 3
	for i := 0; i < len(args); i += 1 {
		arg := args[i]
		if arg == "-t" || arg == "--timeout" {
			if i + 1 >= len(args) {
				fmt.eprintln("usage: termctl cancel <id|name> [-t sec]")
				return 0, false
			}
			sec, parse_ok := decimal.parse_int(args[i + 1])
			if !parse_ok || sec <= 0 {
				fmt.eprintln("-t takes a positive number of seconds")
				return 0, false
			}
			timeout_sec = sec
			i += 1
		} else {
			fmt.eprintfln("unknown option: %s", arg)
			return 0, false
		}
	}
	return timeout_sec, true
}

@(private = "file")
_cancel_check_preconditions :: proc(
	id: u32,
	snap: proto.Snapshot,
) -> (code: int, should_stop: bool) {
	if snap.exited {
		fmt.eprintfln("session %d has exited", id)
		return EXIT_EXITED, true
	}
	if snap.alt_screen || snap.prompt_state == .None {
		pname := snap.process if len(snap.process) > 0 else "this program"
		fmt.printfln(
			"cancel stops shell commands: for %s use send --key Escape, or signal",
			pname,
		)
		return EXIT_ERROR, true
	}
	if (snap.prompt_state == .Prompt || snap.prompt_state == .Input) &&
	   snap.output_end != -1 {
		fmt.println("nothing is running")
		return EXIT_OK, true
	}
	return EXIT_OK, false
}

@(private = "file")
_cancel_fail_exit :: proc(err: plat_ipc.Error, id: u32) -> int {
	#partial switch err.kind {
	case .None: return EXIT_OK
	case .Interrupted: return EXIT_INTERRUPTED
	case .No_Server:
		fmt.eprintln("termctl: no session is running")
		return EXIT_USAGE
	case .Permission_Denied:
		fmt.eprintfln("termctl: %s", rt.error_text(err))
		return EXIT_REJECTED
	case .Closed:
		fmt.eprintln("termctl: the session core went away")
		return EXIT_USAGE
	}
	#partial switch err.kind {
	case .Failed:
		switch proto.Fail_Code(err.code) {
		case .Not_Found:
			fmt.eprintfln("no session %d", id)
			return EXIT_ERROR
		case .Exited:
			fmt.eprintfln("session %d has exited", id)
			return EXIT_EXITED
		case .Busy:
			fmt.eprintfln("held by %s", rt.error_text(err))
			return EXIT_REJECTED
		case .Bad_Request, .Spawn_Failed: return EXIT_ERROR
		case .Unsupported, .Forbidden: return EXIT_REJECTED
		case .Timeout: return EXIT_TIMEOUT
		case .Name_Taken: return EXIT_USAGE
		}
	}
	fmt.eprintfln("term: %s", rt.error_text(err))
	return EXIT_ERROR
}

@(private = "file")
_cancel_send_sigint :: proc(
	cli: ^plat_ipc.Client,
	id: u32,
) -> (code: int, ok: bool) {
	err := api.api_signal(cli, id, 2, 2 * time.Second)
	if err.kind != .None {
		return _cancel_fail_exit(err, id), false
	}
	return EXIT_OK, true
}

@(private = "file")
_cancel_snapshot :: proc(
	cli: ^plat_ipc.Client,
	id: u32,
) -> (snap: proto.Snapshot, code: int, ok: bool) {
	err: plat_ipc.Error
	snap, err = api.api_snapshot(cli, id, 0, -1, context.temp_allocator, 2 * time.Second)
	if err.kind != .None {
		return {}, _cancel_fail_exit(err, id), false
	}
	return snap, EXIT_OK, true
}

@(private = "file")
_cancel_loop :: proc(cli: ^plat_ipc.Client, id: u32, timeout_sec: int) -> int {
	deadline := time.now()._nsec + i64(timeout_sec) * 1_000_000_000
	next_sig_ns := time.now()._nsec
	for {
		now := time.now()._nsec
		if now >= next_sig_ns {
			code, ok := _cancel_send_sigint(cli, id)
			if !ok do return code
			next_sig_ns = now + 500 * 1_000_000
		}
		time.sleep(50 * time.Millisecond)
		snap, code, ok := _cancel_snapshot(cli, id)
		if !ok do return code
		if snap.exited {
			fmt.printfln("stopped (exited %d)", snap.exit_code)
			return EXIT_OK
		}
		stopped := (snap.prompt_state == .Prompt || snap.prompt_state == .Input) ||
			(snap.has_cmd_exit && snap.output_end != -1)
		if stopped {
			fmt.printfln("stopped (exit %d)", snap.cmd_exit_code)
			return EXIT_OK
		}
		if time.now()._nsec >= deadline {
			fmt.printfln(
				"did not stop after %ds: signal %d TERM or KILL",
				timeout_sec,
				id,
			)
			return CANCEL_EXIT_STILL_RUNNING
		}
	}
}
