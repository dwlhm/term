package term

// `term client connect | attach <scheme>:<target>`: sessions of another
// machine, through a helper outside Term. Term knows no scheme: it runs
// `term-adapter-<scheme> connect <target> <dir>` from PATH (like git's
// remote helpers), waits for the helper's `<dir>/core.sock` (a session link
// to the other machine), then runs a command with TERM_SESSION_DIR=<dir>,
// so every term command in it reaches that machine. When the command ends
// the helper is stopped and the dir removed; when the helper ends first, so
// does the command.

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import "core:time"
import decimal "../../../packages/decimal"
import api "../../features/session_api"
import cli "../cli"

REMOTE_READY_WAIT :: 20 * time.Second

// _remote_sig: the last SIGHUP or SIGTERM connect got (0 = none): passed on
// to the command, and connect still stops the helper and removes the dir.
// SIGINT is caught and dropped: the command, in the same terminal, gets it
// itself (a caught signal is reset by exec; an ignored one would be kept).
@(private = "file")
_remote_sig: i32

@(private = "file")
_on_remote_signal :: proc "c" (sig: posix.Signal) {
	if sig != .SIGINT do intrinsics.atomic_store(&_remote_sig, i32(sig))
}

@(private = "file")
_remote_signals :: proc() {
	act := posix.sigaction_t{sa_handler = _on_remote_signal}
	posix.sigemptyset(&act.sa_mask)
	for sig in ([]posix.Signal{.SIGHUP, .SIGTERM, .SIGINT}) do posix.sigaction(sig, &act, nil)
}

// remote_target: "<scheme>:<target>" (scheme: a letter, then letters,
// digits, + or -); ok = false for anything else (a local session id).
remote_target :: proc(s: string) -> (scheme, target: string, ok: bool) {
	at := strings.index_byte(s, ':')
	if at <= 0 || at == len(s) - 1 do return
	for b, i in transmute([]u8)s[:at] {
		letter := b | 0x20 >= 'a' && b | 0x20 <= 'z'
		if !letter && (i == 0 || !(b >= '0' && b <= '9' || b == '+' || b == '-')) do return
	}
	return s[:at], s[at + 1:], true
}

// _client_attach_remote: attach <scheme>:<target> <id> [--tty]: a window of
// its own (term --attach-window, a secondary window on that machine's core),
// or this terminal with --tty (termctl attach; the default where there is
// no window: SSH).
@(private)
_client_attach_remote :: proc(args: []string) -> int {
	scheme, target: string
	ok := len(args) > 0
	if ok do scheme, target, ok = remote_target(args[0])
	id := ""
	tty := false
	if ok do for a in args[1:] {
		if a == "--tty" {
			tty = true
		} else if _, is_id := api.api_parse_id(a); is_id && id == "" {
			id = a
		} else {
			ok = false
		}
	}
	if !ok || id == "" {
		fmt.eprintln(APP_CLIENT_USAGE)
		return cli.EXIT_USAGE
	}
	if os.get_env("SSH_TTY", context.temp_allocator) != "" && posix.isatty(posix.STDIN_FILENO) do tty = true
	if !tty {
		exe, _ := os.get_executable_path(context.temp_allocator)
		return remote_run(scheme, target, {exe, "--attach-window", id})
	}
	termctl := cli.termctl_exe()
	if termctl == "" {
		fmt.eprintfln("term: no %s beside this term", cli.TERMCTL_BIN)
		return cli.EXIT_ERROR
	}
	return remote_run(scheme, target, {termctl, "attach", id})
}

// _client_connect: connect <scheme>:<target> [-- command…] (default $SHELL).
@(private)
_client_connect :: proc(args: []string) -> int {
	if len(args) == 0 do return _connect_usage()
	scheme, target, ok := remote_target(args[0])
	if !ok do return _connect_usage()
	cmd := args[2:] if len(args) > 1 && args[1] == "--" else nil
	if len(args) > 1 && cmd == nil do return _connect_usage()
	if len(cmd) == 0 {
		cmd = {os.get_env("SHELL", context.temp_allocator)}
		if cmd[0] == "" do cmd[0] = "/bin/sh"
	}
	return remote_run(scheme, target, cmd)
}

@(private = "file")
_connect_usage :: proc() -> int {
	fmt.eprintln("usage: term client connect <scheme>:<target> [-- <command…>]   (e.g. ssh:server; default: $SHELL)")
	return cli.EXIT_USAGE
}

// remote_run runs cmd against the other machine; its exit code (1: the
// helper could not connect, or ended while cmd ran).
remote_run :: proc(scheme, target: string, cmd: []string) -> int {
	helper := _on_path(fmt.tprintf("term-adapter-%s", scheme))
	if helper == "" {
		fmt.eprintfln("term: no term-adapter-%s on PATH (the helper for %s: targets)", scheme, scheme)
		return cli.EXIT_ERROR
	}
	_remote_signals()
	dir := _remote_dir()
	if dir == "" {
		fmt.eprintln("term: cannot make a private dir for the connection")
		return cli.EXIT_ERROR
	}
	defer _remote_dir_remove(dir)
	h, err := os.process_start({command = {helper, "connect", target, dir}, stdin = os.stdin, stdout = os.stderr, stderr = os.stderr})
	if err != nil {
		fmt.eprintfln("term: cannot run %s: %v", helper, err)
		return cli.EXIT_ERROR
	}
	defer _stop(h)
	if !_wait_ready(h, dir) {
		fmt.eprintfln("term: %s could not connect to %s", filepath.base(helper), target)
		return cli.EXIT_ERROR
	}
	env := _remote_env(dir)
	child, cerr := os.process_start({command = cmd, env = env, stdin = os.stdin, stdout = os.stdout, stderr = os.stderr})
	if cerr != nil {
		fmt.eprintfln("term: cannot run %s: %v", cmd[0], cerr)
		return cli.EXIT_ERROR
	}
	return _run_while(child, h, target)
}

// _run_while waits for child, ending it when the helper ends first.
@(private = "file")
_run_while :: proc(child, helper: os.Process, target: string) -> int {
	for {
		if sig := intrinsics.atomic_exchange(&_remote_sig, 0); sig != 0 do _ = posix.kill(posix.pid_t(child.pid), posix.Signal(sig))
		if st, err := os.process_wait(child, 50 * time.Millisecond); err == nil && st.exited do return st.exit_code
		if st, err := os.process_wait(helper, 0); err == nil && st.exited {
			fmt.eprintfln("term: the connection to %s ended", target)
			_ = posix.kill(posix.pid_t(child.pid), .SIGHUP)
			_, _ = os.process_wait(child)
			return cli.EXIT_ERROR
		}
	}
}

@(private = "file")
_wait_ready :: proc(h: os.Process, dir: string) -> bool {
	sock := filepath.join({dir, "core.sock"}, context.temp_allocator) or_else ""
	start := time.tick_now()
	for time.tick_since(start) < REMOTE_READY_WAIT && intrinsics.atomic_load(&_remote_sig) == 0 {
		if os.exists(sock) do return true
		if st, err := os.process_wait(h, 20 * time.Millisecond); err == nil && st.exited do return false
	}
	return false
}

// _stop: SIGTERM, a second to go, then SIGKILL.
@(private = "file")
_stop :: proc(h: os.Process) {
	_ = posix.kill(posix.pid_t(h.pid), .SIGTERM)
	if st, err := os.process_wait(h, time.Second); err == nil && st.exited do return
	_ = os.process_kill(h)
	_, _ = os.process_wait(h)
}

// _remote_env: this environment, aimed at dir (and in no session of it).
@(private = "file")
_remote_env :: proc(dir: string) -> []string {
	env, _ := os.environ(context.temp_allocator)
	out := make([dynamic]string, 0, len(env) + 1, context.temp_allocator)
	for kv in env {
		if strings.has_prefix(kv, "TERM_SESSION_DIR=") || strings.has_prefix(kv, "TERM_SESSION_ID=") do continue
		append(&out, kv)
	}
	append(&out, fmt.tprintf("TERM_SESSION_DIR=%s", dir))
	return out[:]
}

// _remote_dir: a fresh 0700 dir with a short path (a unix socket goes in
// it), named for this process; first the dirs of connects that died without
// removing theirs (a session kill is SIGHUP then SIGKILL at once) go.
@(private = "file")
_remote_dir :: proc() -> string {
	_sweep_stale()
	tmpl := strings.clone_to_cstring(fmt.tprintf("/tmp/term-%d-r-%d-XXXXXX", posix.getuid(), posix.getpid()), context.temp_allocator)
	d := posix.mkdtemp(([^]u8)(tmpl))
	return strings.clone_from_cstring(cstring(d), context.temp_allocator) if d != nil else ""
}

// _sweep_stale removes /tmp/term-<uid>-r-<pid>-* dirs whose pid is gone.
@(private = "file")
_sweep_stale :: proc() {
	prefix := fmt.tprintf("term-%d-r-", posix.getuid())
	files, err := os.read_directory_by_path("/tmp", -1, context.temp_allocator)
	if err != nil do return
	for f in files {
		if !strings.has_prefix(f.name, prefix) || f.type != .Directory do continue
		rest := f.name[len(prefix):]
		dash := strings.index_byte(rest, '-')
		if dash <= 0 do continue
		pid, ok := decimal.parse_u32(rest[:dash])
		if !ok || pid == 0 || pid > u32(max(i32)) do continue // a pid_t, never a group (negative)
		if posix.kill(posix.pid_t(pid), posix.Signal(0)) != .OK && posix.errno() == .ESRCH do _remote_dir_remove(f.fullpath)
	}
}

// _remote_dir_remove: the dir and what a helper left in it (no subdirs).
@(private = "file")
_remote_dir_remove :: proc(dir: string) {
	if files, err := os.read_directory_by_path(dir, -1, context.temp_allocator); err == nil {
		for f in files do _ = os.remove(f.fullpath)
	}
	_ = os.remove(dir)
}

// _on_path: name's path on PATH ("" = not found or not executable).
@(private = "file")
_on_path :: proc(name: string) -> string {
	for dir in strings.split(os.get_env("PATH", context.temp_allocator), ":", context.temp_allocator) {
		if dir == "" do continue
		p := filepath.join({dir, name}, context.temp_allocator) or_else ""
		if posix.access(strings.clone_to_cstring(p, context.temp_allocator), {.X_OK}) == .OK do return p
	}
	return ""
}
