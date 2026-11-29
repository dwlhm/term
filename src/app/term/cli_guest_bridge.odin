package term

// `termctl guest <g>` is an sshd forced command: the owner picks <g> in
// authorized_keys, so the remote party cannot choose its own grant. The
// bridge loads the owner's contract file, narrows its own core link once as
// principal <g>, and carries stdio to that link. No OS auth, no new core.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import proto "../../features/session_proto"

GUEST_BRIDGE_USAGE :: "usage: termctl guest <g> [--layout]   (ssh forced command; <g> is a named grant)"

Guest_Bridge_Connect :: proc(name: string, m: proto.Narrow_Request, data: rawptr) -> (posix.FD, int)

app_cli_guest_bridge :: proc(args: []string) -> int {
	return app_cli_guest_bridge_with(args, nil, nil)
}

// A bridge is a bare name, or that name plus the layout channel. `guest … -- cmd` stays the wrapper.
app_cli_guest_bridge_wanted :: proc(args: []string) -> bool {
	if len(args) == 1 do return args[0] != "--" && !strings.has_prefix(args[0], "-")
	if len(args) == 2 do return args[1] == "--layout" && args[0] != "--" && !strings.has_prefix(args[0], "-")
	return false
}

app_cli_guest_bridge_help :: proc() -> int {
	fmt.println(GUEST_BRIDGE_USAGE)
	fmt.println("  <g> comes from argv only; SSH_ORIGINAL_COMMAND is ignored (a guest cannot pick a name)")
	fmt.println("  loads $XDG_CONFIG_HOME/term/grants/<g>.lua; no OS auth: the TTY belongs to the guest")
	fmt.println("  narrows once as principal <g>, then bridges stdin/stdout to an already running core")
	fmt.println("  --layout     bridge group/tab lines to ctl.sock as principal <g> (a second authorized_keys line)")
	fmt.println("  layout lines: group new|ls|rename|close, tab new|close|rename|move; tab new -- cmd spawns first")
	fmt.println(`  authorized_keys: command="termctl guest <g>",no-pty,no-port-forwarding,no-agent-forwarding,no-X11-forwarding ssh-ed25519 …`)
	fmt.println(`  layout key:      command="termctl guest <g> --layout",no-pty,no-port-forwarding,no-agent-forwarding,no-X11-forwarding ssh-ed25519 …`)
	fmt.println("  exits 0 pipe/core ended · 1 grant or core missing · 2 bad argument or broken grant · 5 forbidden")
	return 0
}

app_cli_guest_bridge_with :: proc(args: []string, connect: Guest_Bridge_Connect, data: rawptr) -> int {
	if len(args) == 1 && (args[0] == "--help" || args[0] == "-h") do return app_cli_guest_bridge_help()
	if !app_cli_guest_bridge_wanted(args) {
		fmt.eprintln(GUEST_BRIDGE_USAGE)
		return 2
	}
	name := args[0]
	contract, grant_code := _guest_bridge_grant(name)
	if grant_code != 0 do return grant_code
	if len(args) == 2 do return app_cli_guest_layout_with(name, contract, nil, nil, data)
	m := proto.Narrow_Request{contract = contract, principal = name, remote = true}
	fd, code := _guest_bridge_link(m, connect, data)
	if code != 0 do return code
	defer posix.close(fd)
	transport_bridge(fd)
	return 0
}

@(private = "file")
_guest_bridge_grant :: proc(name: string) -> (res: proto.Contract, code: int) {
	if problem := grant_name_problem(name); problem != "" {
		fmt.eprintfln("termctl guest: %s", problem)
		return {}, 2
	}
	path, ok := grant_path(name)
	if !ok do return {}, 2
	if !os.exists(path) {
		fmt.eprintfln("termctl guest %s: grant not found (Not_Found)", name)
		return {}, 1
	}
	loaded, expired := grant_load(path)
	if !loaded.ok {
		if expired {
			fmt.eprintfln("termctl guest %s: grant expired (Forbidden)", name)
			return {}, 5
		}
		fmt.eprintfln("termctl guest %s: %s", name, loaded.err)
		return {}, 2
	}
	return loaded.contract, 0
}

_guest_bridge_link :: proc(m: proto.Narrow_Request, connect: Guest_Bridge_Connect, data: rawptr) -> (posix.FD, int) {
	if connect != nil do return connect(m.principal, m, data)
	fd, err := transport_narrow(m, false)
	if err.kind != .None {
		if err.kind == .No_Server {
			fmt.eprintfln("termctl guest %s: no session is running", m.principal)
			return -1, 1
		}
		code := app_fail(err)
		return -1, AGENT_EXIT_REJECTED if err.kind == .Failed && err.code == u8(proto.Fail_Code.Forbidden) else code
	}
	if !transport_write_all(1, transmute([]u8)transport_preamble(m.contract)) {
		posix.close(fd)
		return -1, 1
	}
	return fd, 0
}
