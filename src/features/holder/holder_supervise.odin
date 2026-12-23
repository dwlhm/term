package feature_holder

// Core supervision (grace, backoff, idle exit) and the SIGCHLD self-pipe.

import "core:crypto"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:sync"
import "core:sys/posix"
import rt "../session_runtime"
import ipc "../../../packages/ipc"

HOLDER_BACKOFF_MAX_N   :: 6
HOLDER_BACKOFF_CAP_MS  :: 60_000
HOLDER_RESTART_WINDOW  :: 5 * 60 * 1000 // ms: restarts counted for the backoff

Supervisor :: struct {
	grace:        i64, // ns in effect: the start grace until a core linked, then idle
	idle:         i64, // ns, TERM_HOLDER_GRACE_MS: how long it stays once alone again
	no_core:      bool, // TERM_HOLDER_NO_CORE=1: never start a core (tests)
	linked:       bool,
	absent_since: i64, // no core since
	empty_since:  i64, // no session since
	restarts:     [HOLDER_BACKOFF_MAX_N + 2]i64,
	next_restart: int,
}

_supervisor_init :: proc(sup: ^Supervisor, now: i64) {
	buf: [32]u8
	grace_ms := HOLDER_GRACE_MS
	if v, ok := strconv.parse_int(os.get_env(buf[:], "TERM_HOLDER_GRACE_MS")); ok && v >= 0 do grace_ms = v
	// The override shortens only the idle exit: the first core always gets the
	// full start grace, however slowly a loaded machine schedules it.
	sup.idle = _ms(grace_ms)
	sup.grace = max(sup.idle, _ms(HOLDER_GRACE_MS))
	sup.no_core = os.get_env(buf[:], "TERM_HOLDER_NO_CORE") == "1"
	sup.absent_since, sup.empty_since = now, now
}

_supervisor_linked :: proc(sup: ^Supervisor) {
	sup.linked = true
	sup.grace = sup.idle
}

_supervisor_unlinked :: proc(sup: ^Supervisor, now: i64) {
	sup.linked = false
	sup.absent_since = now
}

_supervisor_empty :: proc(sup: ^Supervisor, now: i64) { sup.empty_since = now }

// _supervise_deadline: when to start a core (sessions, no core) or to exit
// (no core, no sessions); NO_DEADLINE while a core is linked.
_supervise_deadline :: proc(h: ^Holder, now: i64) -> i64 {
	sup := &h.sup
	if sup.linked || h.stopping do return NO_DEADLINE
	if h.count == 0 do return max(sup.absent_since, sup.empty_since) + sup.grace
	if sup.no_core do return NO_DEADLINE
	return sup.absent_since + _backoff(sup, now)
}

// _backoff = grace·2^n, n = restarts in the last 5 min (≤ 6), capped at 60 s.
@(private = "file")
_backoff :: proc(sup: ^Supervisor, now: i64) -> i64 {
	n := 0
	for t in sup.restarts do if t != 0 && now - t < _ms(HOLDER_RESTART_WINDOW) do n += 1
	return min(sup.grace << uint(min(n, HOLDER_BACKOFF_MAX_N)), _ms(HOLDER_BACKOFF_CAP_MS))
}

_supervise :: proc(h: ^Holder, now: i64) {
	if now < _supervise_deadline(h, now) do return
	if h.count == 0 {
		h.done = true
		return
	}
	sup := &h.sup
	sup.restarts[sup.next_restart] = now
	sup.next_restart = (sup.next_restart + 1) % len(sup.restarts)
	sup.absent_since = now // the next attempt waits a full (longer) backoff
	_start_core()
}

_random_u64 :: proc() -> u64 {
	b: [8]u8
	crypto.rand_bytes(b[:])
	return transmute(u64)b
}

Signal_State :: struct {
	old_chld:  posix.sigaction_t,
	old_pipe:  posix.sigaction_t,
	installed: bool,
}

@(private = "file")
_sigchld_wake_fd: posix.FD = -1

@(private = "file")
_on_sigchld :: proc "c" (sig: posix.Signal) {
	saved := posix.errno()
	ipc.poll_set_poke_fd(sync.atomic_load(&_sigchld_wake_fd)) // the loop reaps once it wakes
	posix.errno(saved)
}

// _signals_install: SIGCHLD → a poke of set, SIGPIPE ignored (children get
// default dispositions back at spawn).
_signals_install :: proc(st: ^Signal_State, set: ^ipc.Poll_Set) -> bool {
	sync.atomic_store(&_sigchld_wake_fd, ipc.poll_set_wake_fd(set))
	act := posix.sigaction_t{sa_handler = _on_sigchld, sa_flags = {.RESTART, .NOCLDSTOP}}
	posix.sigemptyset(&act.sa_mask)
	if posix.sigaction(.SIGCHLD, &act, &st.old_chld) != .OK {
		sync.atomic_store(&_sigchld_wake_fd, posix.FD(-1))
		return false
	}
	ign := posix.sigaction_t{sa_handler = auto_cast posix.SIG_IGN}
	posix.sigemptyset(&ign.sa_mask)
	posix.sigaction(.SIGPIPE, &ign, &st.old_pipe)
	st.installed = true
	return true
}

_signals_restore :: proc(st: ^Signal_State) {
	mask, old_mask: posix.sigset_t
	posix.sigemptyset(&mask)
	posix.sigaddset(&mask, .SIGCHLD)
	posix.pthread_sigmask(.BLOCK, &mask, &old_mask)
	sync.atomic_store(&_sigchld_wake_fd, posix.FD(-1))
	if st.installed {
		posix.sigaction(.SIGCHLD, &st.old_chld, nil)
		posix.sigaction(.SIGPIPE, &st.old_pipe, nil)
		st.installed = false
	}
	posix.pthread_sigmask(.SETMASK, &old_mask, nil)
}

// _start_core launches `libexec/term/core` detached (new session,
// reparented to init) with stdout/stderr appended to core.log (rt.log_path).
@(private = "file")
_start_core :: proc() {
	log_buf: [256]u8
	log_path, log_err := rt.log_path(log_buf[:], rt.CORE_LOG)
	if log_err.kind != .None {
		fmt.eprintfln("holder: cannot start a core: %s", log_err.reason)
		return
	}
	if !rt.spawn_self_as(rt.TIER_CORE_ARGV0, {}, log_path) {
		fmt.eprintfln("holder: cannot start a core: %v", posix.errno())
	}
}
