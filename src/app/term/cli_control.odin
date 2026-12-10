package term

// CLI dispatch by basename(os.args[0]):
//   "termctl" -> client verbs (cli_agent.odin)
//   "termd"   -> owner verbs (cli_termd.odin)
//   "term"    -> GUI and deferred verbs (client attach|connect, transport stdio).
// Exit codes: 0 ok · 1 error · 2 bad usage or no core.

import "core:fmt"
import "core:path/filepath"
import "core:strings"
import "core:time"

import proto "../../features/session_proto"
import plat_ipc "../../../packages/ipc"
import api "../../features/session_api"

TERM_USAGE :: "usage: term [options] | client attach|connect … | transport stdio …"

@(private = "file")
_cli_prog_name :: proc(args: []string) -> string {
	if len(args) == 0 || len(args[0]) == 0 do return "term"
	return filepath.base(args[0])
}

// app_run_control_cli dispatches by basename(args[0]).
// Returns handled = false only for `term` with no args or GUI flags (starts GUI).
app_run_control_cli :: proc(args: []string) -> (handled: bool, exit_code: int) {
	switch _cli_prog_name(args) {
	case "termctl": return true, app_cli_termctl(args[1:])
	case "termd":   return true, app_cli_termd(args[1:])
	}
	if len(args) < 2 do return false, 0
	switch args[1] {
	case "--help", "-h", "help": return true, app_cli_help()
	case "client":               return true, app_cli_client(args[2:])
	case "transport":            return true, app_cli_transport(args[2:])
	}
	if strings.has_prefix(args[1], "-") do return false, 0
	fmt.eprintfln("term: unknown command %q\n%s", args[1], TERM_USAGE)
	return true, 2
}

// _shutdown_core ends the core and every session in it.
@(private = "file")
_shutdown_core :: proc(core_client: ^plat_ipc.Client, prog: string) {
	defer plat_ipc.client_close(core_client)
	_, err := plat_ipc.client_call(core_client, proto.MSG_SHUTDOWN, nil, {timeout = 2000 * time.Millisecond})
	if err.kind != .Failed || err.code != u8(proto.Fail_Code.Forbidden) do return
	rows, lerr := api.api_ls(core_client, context.temp_allocator)
	if lerr.kind != .None do return
	ended := 0
	for row in rows do if api.api_kill(core_client, row.id).kind == .None do ended += 1
	fmt.printfln("%s: this link may end only the sessions it started: ended %d of %d", prog, ended, len(rows))
}

@(private)
_stop_session_dir :: proc(force: bool, prog: string) -> int {
	dir_buf: [256]u8
	_, derr := proto.session_dir(dir_buf[:])
	if derr.kind != .None {
		fmt.eprintfln("%s: cannot use this session dir: %s", prog, plat_ipc.error_message(derr) if derr.reason == "" else derr.reason)
		return 1
	}
	core_client: plat_ipc.Client
	core_running := proto.session_open(&core_client, .Cli, false).kind == .None
	if !core_running {
		fmt.printfln("%s: not running", prog)
		return 0
	}
	_shutdown_core(&core_client, prog)
	fmt.printfln("%s stopped.", prog)
	return 0
}

// app_control_request is ipc.line_call with a short backoff while the .Line
// server sheds load: it answers overload in-band as "err busy\n".
app_control_request :: proc(at: plat_ipc.Endpoint, line: string, out: []u8) -> (reply: string, err: plat_ipc.Error) {
	backoff := 25 * time.Millisecond
	for attempt in 0..<5 {
		reply, err = plat_ipc.line_call(at, line, out)
		if err.kind != .None || reply != "err busy\n" || attempt == 4 do return
		time.sleep(backoff)
		backoff *= 2
	}
	return
}
