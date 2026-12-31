package feature_session_runtime

// Where term's sockets and logs live, from the environment: the session dir
// ($TERM_SESSION_DIR or $TMPDIR/term-<uid>), the control socket in it (or
// $TERM_CTL_SOCK) and the tier logs. packages/ipc knows none
// of these names; it validates whatever dir it is given.

import "core:fmt"
import "core:os"
import "core:sys/posix"
import ipc "../../../packages/ipc"

// SESSION_ID_ENV names the session a program runs in (set for every spawn,
// last so it wins over an inherited one): `term session` verbs default to it.
SESSION_ID_ENV :: "TERM_SESSION_ID"
// AGENT_ENV tells a program which terminal host and session it runs in, and
// how to read that host's guide (overwrites any outer host's value).
AGENT_ENV :: "AGENT_ENV"
SESSION_DIR_ENV :: "TERM_SESSION_DIR" // a private session (Standalone runs, tests)
// "1": one viewer process owns the session dir (client_use_private_session):
// the core ends every session when that owner's last viewer link goes.
SESSION_OWNED_ENV :: "TERM_SESSION_OWNED"
// SESSION_ENV_CLEAN in a CREATE's env list asks for a clean environment
// (`term session new --clean-env`); the holder takes it out before the spawn.
// It is an env entry, not a field, because the spawn body reaches holders
// byte for byte (HOLDER_VERSION): an older holder just sets the variable.
SESSION_ENV_CLEAN :: "TERM_SESSION_ENV=clean"

CTL_SOCK_ENV :: "TERM_CTL_SOCK" // the control socket, used as is

// HOME_ENV: the user's home, which a title shows as "~".
HOME_ENV :: "HOME"

// ctl_socket_path writes the control socket path into buf: $TERM_CTL_SOCK as
// is (the IPC package validates its dir wherever it is used), otherwise
// "<session_dir>/ctl.sock". The GUI a verb reaches is the one of its own
// session dir, so a sandbox never reaches the user's window.
// .Unsafe_Path when the dir is not private or the path does not fit
// sockaddr_un.sun_path or buf.
ctl_socket_path :: proc(buf: []u8) -> (path: string, err: ipc.Error) {
	env: [256]u8
	override: string
	if override, err = _env(env[:], CTL_SOCK_ENV); err.kind != .None do return
	if len(override) > 0 {
		if len(override) + 1 > _SUN_PATH || len(override) + 1 > len(buf) do return "", _too_long(override)
		return string(buf[:copy(buf, override)]), {}
	}
	dir_buf: [256]u8
	dir: string
	if dir, err = session_dir(dir_buf[:]); err.kind != .None do return
	if p, ok := session_path(buf, dir, CTL_SOCKET); ok && len(p) < len(buf) do return p, {}
	return "", _too_long(dir)
}

// session_dir: $TERM_SESSION_DIR (created 0700) or $TMPDIR/term-<uid>. Both
// are validated private to us; an override that cannot be read is an error,
// never the shared dir.
// .Unsafe_Path when the dir leaves no room for its sockets (SESSION_SOCKET_NAME_MAX).
session_dir :: proc(buf: []u8) -> (dir: string, err: ipc.Error) {
	env: [256]u8
	override: string
	if override, err = _env(env[:], SESSION_DIR_ENV); err.kind != .None do return
	if len(override) == 0 {
		if dir, err = ipc.private_dir(buf, APP_NAME); err.kind != .None do return
		if !_sockets_fit(dir) do return "", _too_long(dir)
		return
	}
	if !_sockets_fit(override) || len(override) > len(buf) do return "", _too_long(override)
	dir = string(buf[:copy(buf, override)])
	return dir, _ensure_private_dir(dir)
}

// _env: the variable key into buf; "" when unset or empty, .Unsafe_Path when
// it is longer than buf (os.lookup_env would report it as empty).
@(private = "file")
_env :: proc(buf: []u8, key: string) -> (string, ipc.Error) {
	v, err := os.lookup_env(buf, key)
	if err == .Buffer_Full do return "", _unsafe(key, "is too long")
	return v, {}
}

// session_path joins dir and name into buf, checking sun_path.
session_path :: proc(buf: []u8, dir, name: string) -> (string, bool) {
	path := fmt.bprintf(buf, "%s/%s", dir, name)
	return path, len(path) == len(dir) + 1 + len(name) && len(path) + 1 <= _SUN_PATH
}

@(private = "file")
_ensure_private_dir :: proc(dir: string) -> ipc.Error {
	cbuf: [256]u8
	cpath, ok := _cstr(cbuf[:], dir)
	if !ok do return _too_long(dir)
	if posix.mkdir(cpath, posix.S_IRWXU) != .OK && posix.errno() != .EEXIST do return _unsafe(dir, "cannot be created")
	st: posix.stat_t
	switch {
	case posix.lstat(cpath, &st) != .OK:             return _unsafe(dir, "cannot be read")
	case !posix.S_ISDIR(st.st_mode):                 return _unsafe(dir, "is not a directory")
	case st.st_uid != posix.getuid():                return _unsafe(dir, "belongs to another user")
	case st.st_mode & (posix.S_IRWXG + posix.S_IRWXO) != {}: return _unsafe(dir, "is open to group or others")
	}
	return {}
}

@(private = "file")
_unsafe :: proc(path, why: string) -> ipc.Error {
	return {kind = .Unsafe_Path, reason = fmt.tprintf("%s %s", path, why)}
}

// SESSION_SOCKET_NAME_MAX: the longest socket name a tier binds in the
// session dir, the holder's "h.<8 hex>.sock" (session_core asserts it fits).
// session_dir refuses a dir these names and sun_path's NUL do not fit after.
SESSION_SOCKET_NAME_MAX :: 15
CTL_SOCKET              :: "ctl.sock"

#assert(len(CORE_SOCKET) <= SESSION_SOCKET_NAME_MAX)
#assert(len(HISTORY_SOCKET) <= SESSION_SOCKET_NAME_MAX)
#assert(len(CTL_SOCKET) <= SESSION_SOCKET_NAME_MAX)

@(private = "file")
_sockets_fit :: proc(dir: string) -> bool { return len(dir) + 1 + SESSION_SOCKET_NAME_MAX < _SUN_PATH }

@(private)
_too_long :: proc(path: string) -> ipc.Error { return _unsafe(path, "is too long for a unix socket") }

// log_path is where a detached tier appends its stdout/stderr: the shared
// $TMPDIR/term-<uid> dir whatever the overrides, so a private session dir
// holds nothing but sockets and is removed when its last tier exits. A log is
// a plain file, so the unix socket length limit does not apply.
log_path :: proc(buf: []u8, name: string) -> (string, ipc.Error) {
	dir_buf: [256]u8
	dir, err := ipc.private_dir(dir_buf[:], APP_NAME)
	if err.kind != .None do return "", err
	path := fmt.bprintf(buf, "%s/%s", dir, name)
	if len(path) != len(dir) + 1 + len(name) do return "", _unsafe(fmt.tprintf("%s/%s", dir, name), "does not fit its buffer")
	return path, {}
}

@(private)
_SUN_PATH :: len(posix.sockaddr_un{}.sun_path)

// _cstr: path as a C string in buf; false when it does not fit.
@(private)
_cstr :: proc(buf: []u8, path: string) -> (cstring, bool) {
	if len(path) + 1 > len(buf) do return nil, false
	copy(buf, path)
	buf[len(path)] = 0
	return cstring(raw_data(buf)), true
}
