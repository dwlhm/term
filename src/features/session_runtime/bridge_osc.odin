package feature_session_runtime

// Authenticated in-band OSC 8402 auto-bridge helpers shared by `term-core`
// (PTY host) and `client_vt` (`termctl attach` TTY guest).
//
// Wire framing, chunking (<= 4 KiB), base64, Noise XX, and AEAD live solely
// in the internal `term-bridge` Rust helper (`term-bridge osc`); this file
// provides StrictModes 0600 pin lookup, zero-alloc OSC 8402 scanning, and
// leak-free child lifecycle management.

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"
import ipc "../../../packages/ipc"
import wait "../../../packages/wait"

OSC_BRIDGE_CODE   :: 8402
BRIDGE_OSC_MAX    :: 4096
BRIDGE_KEY_PREFIX :: "x25519:"
BRIDGE_KEY_LEN    :: len(BRIDGE_KEY_PREFIX) + 43 // unpadded base64 of 32 bytes
BRIDGE_STOP_MS    :: 500

Bridge_Role :: enum u8 {
	Dialer,
	Acceptor,
}

Bridge_Proc :: struct {
	active:   bool,
	pid:      posix.pid_t,
	in_fd:    posix.FD, // write end -> term-bridge stdin (non-blocking)
	out_fd:   posix.FD, // read end  <- term-bridge stdout (non-blocking)
	peer_buf: [64]u8,
	peer_len: int,
}

// bridge_parse_announce parses the OSC 8402 payload `1;A;x25519:<43-char b64>`.
bridge_parse_announce :: proc(payload: string) -> (pubkey: string, ok: bool) {
	if !strings.has_prefix(payload, "1;A;") do return "", false
	k := payload[4:]
	if len(k) != BRIDGE_KEY_LEN || !strings.has_prefix(k, BRIDGE_KEY_PREFIX) do return "", false
	for i in len(BRIDGE_KEY_PREFIX) ..< len(k) {
		ch := k[i]
		is_b64 := (ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '+' || ch == '/'
		if !is_b64 do return "", false
	}
	return k, true
}

// bridge_format_announce formats `ESC ] 8402 ; 1 ; A ; <pubkey> ESC \`.
bridge_format_announce :: proc(buf: []u8, pubkey: string) -> []u8 {
	n := len("\x1b]8402;1;A;") + len(pubkey) + 2
	if n > len(buf) do return nil
	off := copy(buf, "\x1b]8402;1;A;")
	off += copy(buf[off:], pubkey)
	buf[off], buf[off + 1] = 0x1b, '\\'
	return buf[:off + 2]
}

// bridge_format_osc wraps an OSC 8402 payload into `ESC ] 8402 ; <payload> ESC \`.
bridge_format_osc :: proc(buf: []u8, payload: string) -> []u8 {
	n := len("\x1b]8402;") + len(payload) + 2
	if n > len(buf) || n > BRIDGE_OSC_MAX do return nil
	off := copy(buf, "\x1b]8402;")
	off += copy(buf[off:], payload)
	buf[off], buf[off + 1] = 0x1b, '\\'
	return buf[:off + 2]
}

// _bridge_peers_dir resolves `$XDG_CONFIG_HOME/term/bridge/peers` (or `$HOME/.config/...`).
@(private = "file")
_bridge_peers_dir :: proc(buf: []u8) -> (dir: string, ok: bool) {
	env_buf: [512]u8
	if xdg := os.get_env(env_buf[:], "XDG_CONFIG_HOME"); len(xdg) > 0 {
		trimmed := strings.trim_right(xdg, "/")
		s := fmt.bprintf(buf, "%s/%s/bridge/peers", trimmed, APP_NAME)
		return s, len(s) > 0 && len(s) < len(buf)
	}
	if home := os.get_env(env_buf[:], "HOME"); len(home) > 0 {
		trimmed := strings.trim_right(home, "/")
		s := fmt.bprintf(buf, "%s/.config/%s/bridge/peers", trimmed, APP_NAME)
		return s, len(s) > 0 && len(s) < len(buf)
	}
	return "", false
}

// _stat_strict_0600 checks that cpath is a regular file (never a symlink),
// owned by this uid, and not accessible to group or others.
@(private = "file")
_stat_strict_0600 :: proc(cpath: cstring, want_dir: bool) -> bool {
	st: posix.stat_t
	if posix.lstat(cpath, &st) != .OK do return false
	if posix.S_ISLNK(st.st_mode) do return false
	if want_dir {
		if !posix.S_ISDIR(st.st_mode) do return false
	} else {
		if !posix.S_ISREG(st.st_mode) do return false
	}
	if st.st_uid != posix.getuid() do return false
	if st.st_mode & {.IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH} != {} do return false
	return true
}

// bridge_has_any_pin reports whether at least one `.pub` file exists in the
// strict-checked peers directory.
bridge_has_any_pin :: proc() -> bool {
	dir_buf, cbuf: [1024]u8
	dir, ok := _bridge_peers_dir(dir_buf[:])
	if !ok do return false
	cdir, cok := _cstr(cbuf[:], dir)
	if !cok || !_stat_strict_0600(cdir, true) do return false
	d := posix.opendir(cdir)
	if d == nil do return false
	defer posix.closedir(d)
	for {
		ent := posix.readdir(d)
		if ent == nil do break
		name := string(cstring(&ent.d_name[0]))
		if strings.has_suffix(name, ".pub") && len(name) > 4 do return true
	}
	return false
}

// bridge_find_peer_by_key scans `$XDG_CONFIG_HOME/term/bridge/peers/*.pub`
// (StrictModes 0600, no symlinks) and returns the peer name matching `pubkey`.
bridge_find_peer_by_key :: proc(pubkey: string, name_buf: []u8) -> (name: string, ok: bool) {
	if len(pubkey) != BRIDGE_KEY_LEN || !strings.has_prefix(pubkey, BRIDGE_KEY_PREFIX) do return "", false
	dir_buf, cdir_buf: [1024]u8
	dir, dok := _bridge_peers_dir(dir_buf[:])
	if !dok do return "", false
	cdir, cok := _cstr(cdir_buf[:], dir)
	if !cok || !_stat_strict_0600(cdir, true) do return "", false
	d := posix.opendir(cdir)
	if d == nil do return "", false
	defer posix.closedir(d)
	uid := posix.getuid()
	for {
		ent := posix.readdir(d)
		if ent == nil do break
		fname := string(cstring(&ent.d_name[0]))
		if len(fname) <= 4 || fname[0] == '.' || !strings.has_suffix(fname, ".pub") do continue
		peer := fname[:len(fname) - 4]
		if len(peer) == 0 || len(peer) > len(name_buf) do continue
		pbuf, cpath_buf: [1024]u8
		fpath := fmt.bprintf(pbuf[:], "%s/%s", dir, fname)
		cpath, pcok := _cstr(cpath_buf[:], fpath)
		if !pcok do continue
		fd := posix.open(cpath, {.NONBLOCK, .CLOEXEC} | ipc.open_nofollow())
		if fd < 0 do continue
		st: posix.stat_t
		safe := posix.fstat(fd, &st) == .OK &&
			posix.S_ISREG(st.st_mode) &&
			st.st_uid == uid &&
			(st.st_mode & {.IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH} == {})
		if !safe {
			posix.close(fd)
			continue
		}
		fbuf: [128]u8
		n := posix.read(fd, raw_data(fbuf[:]), len(fbuf))
		posix.close(fd)
		if n <= 0 do continue
		line := strings.trim_space(string(fbuf[:n]))
		if line == pubkey {
			copied := copy(name_buf, peer)
			return string(name_buf[:copied]), true
		}
	}
	return "", false
}

// bridge_own_pubkey runs `term-bridge id` once to obtain this node's X25519
// public key (`x25519:<b64>`). Returns false when `term-bridge` is unavailable.
bridge_own_pubkey :: proc(buf: []u8) -> (key: string, ok: bool) {
	if len(buf) < BRIDGE_KEY_LEN do return "", false
	exe_buf, exe_c_buf: [1024]u8
	exe := helper_exe(exe_buf[:], BRIDGE_HELPER)
	if exe == "" do return "", false
	exe_c, exe_ok := _cstr(exe_c_buf[:], exe)
	if !exe_ok do return "", false
	p: [2]posix.FD
	if posix.pipe(&p) != .OK do return "", false
	_ = posix.fcntl(p[0], .SETFD, c.int(posix.FD_CLOEXEC))
	_ = posix.fcntl(p[1], .SETFD, c.int(posix.FD_CLOEXEC))
	pid := posix.fork()
	if pid < 0 {
		posix.close(p[0])
		posix.close(p[1])
		return "", false
	}
	if pid == 0 {
		posix.close(p[0])
		null_fd := posix.open("/dev/null", {.RDWR})
		if null_fd >= 0 {
			posix.dup2(null_fd, 0)
			posix.dup2(null_fd, 2)
			if null_fd > 2 do posix.close(null_fd)
		}
		posix.dup2(p[1], 1)
		if p[1] > 2 do posix.close(p[1])
		argv := [3]cstring{exe_c, "id", nil}
		posix.execv(exe_c, raw_data(argv[:]))
		posix._exit(127)
	}
	posix.close(p[1])
	raw: [256]u8
	total := 0
	for total < len(raw) {
		n := posix.read(p[0], raw_data(raw[total:]), uint(len(raw) - total))
		if n < 0 && posix.errno() == .EINTR do continue
		if n <= 0 do break
		total += int(n)
	}
	posix.close(p[0])
	status: c.int
	for posix.waitpid(pid, &status, {}) == -1 && posix.errno() == .EINTR {}
	if !posix.WIFEXITED(status) || posix.WEXITSTATUS(status) != 0 do return "", false
	text := string(raw[:total])
	nl := strings.index_byte(text, '\n')
	line := strings.trim_space(text[:nl] if nl >= 0 else text)
	if len(line) != BRIDGE_KEY_LEN || !strings.has_prefix(line, BRIDGE_KEY_PREFIX) do return "", false
	n := copy(buf, line)
	return string(buf[:n]), true
}

@(private = "file")
_set_nonblock_cloexec :: proc(fd: posix.FD) {
	_ = posix.fcntl(fd, .SETFD, c.int(posix.FD_CLOEXEC))
	fl := posix.fcntl(fd, .GETFL)
	if fl >= 0 do _ = posix.fcntl(fd, .SETFL, fl | c.int(posix.O_NONBLOCK))
}

// bridge_proc_start spawns `term-bridge osc --role <dialer|acceptor> --peer <peer>`
// with non-blocking stdin/stdout pipes.
bridge_proc_start :: proc(bp: ^Bridge_Proc, role: Bridge_Role, peer: string) -> bool {
	if bp == nil || bp.active || len(peer) == 0 || len(peer) > len(bp.peer_buf) do return false
	exe_buf, exe_c_buf, peer_c_buf: [1024]u8
	exe := helper_exe(exe_buf[:], BRIDGE_HELPER)
	if exe == "" do return false
	exe_c, exe_ok := _cstr(exe_c_buf[:], exe)
	peer_c, peer_ok := _cstr(peer_c_buf[:], peer)
	if !exe_ok || !peer_ok do return false

	in_pipe, out_pipe: [2]posix.FD
	if posix.pipe(&in_pipe) != .OK do return false
	if posix.pipe(&out_pipe) != .OK {
		posix.close(in_pipe[0])
		posix.close(in_pipe[1])
		return false
	}
	_ = posix.fcntl(in_pipe[0], .SETFD, c.int(posix.FD_CLOEXEC))
	_ = posix.fcntl(in_pipe[1], .SETFD, c.int(posix.FD_CLOEXEC))
	_ = posix.fcntl(out_pipe[0], .SETFD, c.int(posix.FD_CLOEXEC))
	_ = posix.fcntl(out_pipe[1], .SETFD, c.int(posix.FD_CLOEXEC))

	role_c: cstring = "dialer" if role == .Dialer else "acceptor"
	pid := posix.fork()
	if pid < 0 {
		posix.close(in_pipe[0]); posix.close(in_pipe[1])
		posix.close(out_pipe[0]); posix.close(out_pipe[1])
		return false
	}
	if pid == 0 {
		posix.close(in_pipe[1])
		posix.close(out_pipe[0])
		posix.dup2(in_pipe[0], 0)
		posix.dup2(out_pipe[1], 1)
		null_fd := posix.open("/dev/null", {.WRONLY})
		if null_fd >= 0 {
			posix.dup2(null_fd, 2)
			if null_fd > 2 do posix.close(null_fd)
		}
		if in_pipe[0] > 2 do posix.close(in_pipe[0])
		if out_pipe[1] > 2 do posix.close(out_pipe[1])
		// Run in its own process group so PTY SIGHUP/SIGKILL on the parent does
		// not hard-kill term-bridge before it sees stdin EOF and unlinks its socket.
		_ = posix.setpgid(0, 0)
		empty: posix.sigset_t
		posix.sigemptyset(&empty)
		posix.pthread_sigmask(.SETMASK, &empty, nil)
		argv := [7]cstring{exe_c, "osc", "--role", role_c, "--peer", peer_c, nil}
		posix.execv(exe_c, raw_data(argv[:]))
		posix._exit(127)
	}
	posix.close(in_pipe[0])
	posix.close(out_pipe[1])
	_set_nonblock_cloexec(in_pipe[1])
	_set_nonblock_cloexec(out_pipe[0])
	bp.active = true
	bp.pid = pid
	bp.in_fd = in_pipe[1]
	bp.out_fd = out_pipe[0]
	bp.peer_len = copy(bp.peer_buf[:], peer)
	return true
}

// bridge_proc_detach_for_reap closes pipes to signal EOF to `term-bridge` and
// performs a non-blocking waitpid. Returns 0 if already reaped, else the live
// pid for the caller's event loop to reap/escalate asynchronously.
bridge_proc_detach_for_reap :: proc(bp: ^Bridge_Proc) -> posix.pid_t {
	if bp == nil || !bp.active do return 0
	if bp.in_fd >= 0 {
		posix.close(bp.in_fd)
		bp.in_fd = -1
	}
	if bp.out_fd >= 0 {
		posix.close(bp.out_fd)
		bp.out_fd = -1
	}
	pid := bp.pid
	bp.pid = 0
	bp.active = false
	bp.peer_len = 0
	if pid <= 0 do return 0
	status: c.int
	if posix.waitpid(pid, &status, {.NOHANG}) != 0 do return 0
	return pid
}

// bridge_proc_stop closes pipes and terminates `term-bridge` cleanly without
// leaving zombie processes or open FDs.
bridge_proc_stop :: proc(bp: ^Bridge_Proc) {
	pid := bridge_proc_detach_for_reap(bp)
	if pid <= 0 do return
	bridge_pid_stop_blocking(pid)
}

// bridge_pid_stop_blocking waits up to BRIDGE_STOP_MS for a detached bridge pid
// to exit on EOF, then escalates to SIGTERM and finally SIGKILL.
bridge_pid_stop_blocking :: proc(pid: posix.pid_t) {
	if pid <= 0 do return
	status: c.int
	r := posix.waitpid(pid, &status, {.NOHANG})
	if r != 0 do return
	deadline := time.tick_now()._nsec + BRIDGE_STOP_MS * 1_000_000
	for time.tick_now()._nsec < deadline {
		r = posix.waitpid(pid, &status, {.NOHANG})
		if r != 0 do return
		time.sleep(5 * time.Millisecond)
	}
	_ = posix.kill(pid, .SIGTERM)
	term_deadline := time.tick_now()._nsec + BRIDGE_STOP_MS * 1_000_000
	for time.tick_now()._nsec < term_deadline {
		r = posix.waitpid(pid, &status, {.NOHANG})
		if r != 0 do return
		time.sleep(5 * time.Millisecond)
	}
	_ = posix.kill(pid, .SIGKILL)
	for posix.waitpid(pid, &status, {}) == -1 && posix.errno() == .EINTR {}
}

@(private = "file")
_BRIDGE_FD_OPS := wait.Source_Ops{
	os_handle = proc "contextless" (raw: uintptr) -> uintptr { return raw },
}

bridge_proc_out_source :: proc(bp: ^Bridge_Proc) -> wait.Source {
	if bp == nil || !bp.active || bp.out_fd < 0 do return {}
	return wait.source_make(&_BRIDGE_FD_OPS, uintptr(bp.out_fd) + 1)
}

bridge_proc_in_source :: proc(bp: ^Bridge_Proc) -> wait.Source {
	if bp == nil || !bp.active || bp.in_fd < 0 do return {}
	return wait.source_make(&_BRIDGE_FD_OPS, uintptr(bp.in_fd) + 1)
}

bridge_proc_read_out :: proc(bp: ^Bridge_Proc, buf: []u8) -> (n: int, eof: bool, would_block: bool) {
	if bp == nil || !bp.active || bp.out_fd < 0 do return 0, true, false
	if len(buf) == 0 do return 0, false, false
	for {
		r := posix.read(bp.out_fd, raw_data(buf), uint(len(buf)))
		if r > 0 do return int(r), false, false
		if r == 0 do return 0, true, false
		e := posix.errno()
		if e == .EINTR do continue
		if e == .EAGAIN || e == .EWOULDBLOCK do return 0, false, true
		return 0, true, false
	}
}

bridge_proc_write_in :: proc(bp: ^Bridge_Proc, data: []u8) -> (n: int, would_block: bool, broken: bool) {
	if bp == nil || !bp.active || bp.in_fd < 0 do return 0, false, true
	if len(data) == 0 do return 0, false, false
	for {
		r := posix.write(bp.in_fd, raw_data(data), uint(len(data)))
		if r > 0 do return int(r), false, false
		if r == 0 do return 0, true, false
		e := posix.errno()
		if e == .EINTR do continue
		if e == .EAGAIN || e == .EWOULDBLOCK do return 0, true, false
		return 0, false, true
	}
}

// ---- Zero-alloc streaming OSC 8402 scanner for `client_vt` stdin ----

Osc_Scan_State :: enum u8 {
	Ground,
	Esc,
	Prefix, // matching "]8402;"
	Body,   // collecting payload after "]8402;"
	Body_Esc,
}

Osc_Scanner :: struct {
	state:       Osc_Scan_State,
	prefix_len:  int,
	prefix_buf:  [8]u8, // holds `ESC ] 8 4 0 2 ;` while matching
	body_buf:    [BRIDGE_OSC_MAX]u8,
	body_len:    int,
	overflow:    bool,
	esc_pending: bool, // single ESC held at end of read; flush after short timeout
}

OSC_BRIDGE_PREFIX :: "\x1b]8402;"

// osc_scanner_feed separates OSC 8402 sequences from keyboard input `src`.
// Non-OSC bytes are appended to `keep`; complete OSC 8402 payloads are passed
// to `on_osc(user, payload)`. Zero heap allocation in the scanner itself.
osc_scanner_feed :: proc(
	sc: ^Osc_Scanner,
	src: []u8,
	keep: ^[dynamic]u8,
	on_osc: proc(user: rawptr, payload: string),
	user: rawptr,
) {
	sc.esc_pending = false
	for b in src {
		switch sc.state {
		case .Ground:
			if b == 0x1b {
				sc.prefix_buf[0] = 0x1b
				sc.prefix_len = 1
				sc.state = .Esc
			} else {
				append(keep, b)
			}
		case .Esc:
			if b == ']' {
				sc.prefix_buf[1] = ']'
				sc.prefix_len = 2
				sc.state = .Prefix
			} else if b == 0x1b {
				append(keep, 0x1b)
				sc.prefix_buf[0] = 0x1b
				sc.prefix_len = 1
			} else {
				append(keep, 0x1b, b)
				sc.prefix_len = 0
				sc.state = .Ground
			}
		case .Prefix:
			prefix := OSC_BRIDGE_PREFIX
			want := prefix[sc.prefix_len]
			if b == want {
				sc.prefix_buf[sc.prefix_len] = b
				sc.prefix_len += 1
				if sc.prefix_len == len(OSC_BRIDGE_PREFIX) {
					sc.body_len = 0
					sc.overflow = false
					sc.state = .Body
				}
			} else {
				append(keep, ..sc.prefix_buf[:sc.prefix_len])
				sc.prefix_len = 0
				if b == 0x1b {
					sc.prefix_buf[0] = 0x1b
					sc.prefix_len = 1
					sc.state = .Esc
				} else {
					append(keep, b)
					sc.state = .Ground
				}
			}
		case .Body:
			if b == 0x07 {
				if !sc.overflow && sc.body_len > 0 && on_osc != nil {
					on_osc(user, string(sc.body_buf[:sc.body_len]))
				}
				sc.body_len = 0
				sc.overflow = false
				sc.state = .Ground
			} else if b == 0x1b {
				sc.state = .Body_Esc
			} else if !sc.overflow {
				if sc.body_len + len(OSC_BRIDGE_PREFIX) + 2 <= BRIDGE_OSC_MAX {
					sc.body_buf[sc.body_len] = b
					sc.body_len += 1
				} else {
					sc.overflow = true
				}
			}
		case .Body_Esc:
			if b == '\\' {
				if !sc.overflow && sc.body_len > 0 && on_osc != nil {
					on_osc(user, string(sc.body_buf[:sc.body_len]))
				}
				sc.body_len = 0
				sc.overflow = false
				sc.state = .Ground
			} else if b == ']' {
				// A new OSC interrupted an unterminated OSC 8402: start matching its prefix.
				sc.body_len = 0
				sc.overflow = false
				sc.prefix_buf[0] = 0x1b
				sc.prefix_buf[1] = ']'
				sc.prefix_len = 2
				sc.state = .Prefix
			} else {
				// Malformed escape inside OSC 8402: drop the incomplete OSC cleanly.
				sc.body_len = 0
				sc.overflow = false
				if b == 0x1b {
					sc.prefix_buf[0] = 0x1b
					sc.prefix_len = 1
					sc.state = .Esc
				} else {
					sc.state = .Ground
				}
			}
		}
	}
	if sc.state == .Esc || sc.state == .Prefix {
		sc.esc_pending = true
	}
}

// osc_scanner_flush_esc flushes a lone trailing ESC (or partial `ESC ]...`
// such as Alt+]) when no follow-up byte arrived within the poll deadline.
osc_scanner_flush_esc :: proc(sc: ^Osc_Scanner, keep: ^[dynamic]u8) -> bool {
	if !sc.esc_pending || (sc.state != .Esc && sc.state != .Prefix) do return false
	sc.esc_pending = false
	if sc.prefix_len > 0 {
		append(keep, ..sc.prefix_buf[:sc.prefix_len])
	}
	sc.prefix_len = 0
	sc.state = .Ground
	return true
}
