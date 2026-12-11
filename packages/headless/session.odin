package headless

// Session: one session as headless keeps it: its terminal model, the
// process facts its holder reports, and the command it was started with.
// A viewer's mirror holds one too, filled from the core's rows.

// COMMAND_MAX: the command a session runs, as a row carries it (the session
// link's ROW_COMMAND_MAX; a parity test keeps them equal).
COMMAND_MAX :: 256

// PROCESS_NAME_MAX: the foreground process name as the holder reports it.
PROCESS_NAME_MAX :: 64

// LOGIN_PROCESS: what the foreground is while a login shell starts.
LOGIN_PROCESS :: "login"

Process_Info :: struct {
	pid:       i32,
	pgid:      i32,
	alive:     bool,
	exit_code: int,
	name_buf:  [PROCESS_NAME_MAX]u8,
	name_len:  int,
	cwd_buf:   [CWD_MAX]u8,
	cwd_len:   int,
}

Session :: struct {
	using model: Terminal_Model,
	info:        Process_Info,
	command_buf: [COMMAND_MAX]u8,
	command_len: int,
}

session_set_info :: proc(s: ^Session, pid, pgid: i32, alive: bool, exit_code: int, name, cwd: string) {
	if s == nil do return
	s.info.pid, s.info.pgid, s.info.alive, s.info.exit_code = pid, pgid, alive, exit_code
	s.info.name_len = copy(s.info.name_buf[:], name)
	s.info.cwd_len = copy(s.info.cwd_buf[:], cwd)
}

session_process_name :: proc(s: ^Session) -> string {
	return string(s.info.name_buf[:s.info.name_len]) if s != nil else ""
}

session_process_cwd :: proc(s: ^Session) -> string {
	return string(s.info.cwd_buf[:s.info.cwd_len]) if s != nil else ""
}

session_set_command :: proc(s: ^Session, cmd: string) {
	if s == nil do return
	s.command_len = copy(s.command_buf[:], cmd)
}

session_command :: proc(s: ^Session) -> string {
	return string(s.command_buf[:s.command_len]) if s != nil else ""
}

// session_is_running_job: the program says it works or waits (OSC 7501),
// the shell says a command runs (OSC 133), or, when neither says, the
// foreground is neither a shell nor login.
session_is_running_job :: proc(s: ^Session) -> bool {
	if s == nil do return false
	#partial switch s.program_status.state {
	case .Working, .Blocked: return true
	case .Done, .Error:      return false
	}
	if s.command_running do return true
	if s.in_prompt do return false
	fg_name := session_process_name(s)
	return len(fg_name) > 0 && fg_name != LOGIN_PROCESS && !is_shell_process(fg_name)
}
