package feature_session_core

// Stopping the core: SIGTERM/SIGINT or core_request_stop are a planned
// restart (core_handover: holders keep every program, the next core restores
// the saved screens). The request pokes the core's Poll_Set, so a stop that
// lands just before the wait still wakes the loop.

import "core:sync"
import "core:sys/posix"
import ipc "../../../packages/ipc"

@(private = "file")
_stop_requested: bool

@(private = "file")
_shutdown_requested: bool

// _stop_wake_fd: the running core's wake pipe write end, -1 when none runs.
@(private = "file")
_stop_wake_fd: posix.FD = -1

@(private = "file")
_stop_old_term: posix.sigaction_t
@(private = "file")
_stop_old_int: posix.sigaction_t
@(private = "file")
_stop_old_pipe: posix.sigaction_t
@(private = "file")
_stop_signals_installed: bool

// core_request_stop asks the running core to stop (as SIGTERM does).
core_request_stop :: proc "contextless" () {
	sync.atomic_store(&_stop_requested, true)
	ipc.poll_set_poke_fd(sync.atomic_load(&_stop_wake_fd))
}

// core_request_shutdown asks the running core to shut down completely (no handover).
core_request_shutdown :: proc "contextless" () {
	sync.atomic_store(&_shutdown_requested, true)
	ipc.poll_set_poke_fd(sync.atomic_load(&_stop_wake_fd))
}

@(private)
_stop_is_requested :: proc() -> bool { return sync.atomic_load(&_stop_requested) }

@(private)
_shutdown_is_requested :: proc() -> bool { return sync.atomic_load(&_shutdown_requested) }

@(private)
_stop_open :: proc(c: ^Core) {
	sync.atomic_store(&_stop_requested, false)
	sync.atomic_store(&_shutdown_requested, false)
	sync.atomic_store(&_stop_wake_fd, ipc.poll_set_wake_fd(&c.set))
}

@(private)
_stop_close :: proc(c: ^Core) {
	fd := ipc.poll_set_wake_fd(&c.set)
	if fd < 0 do return
	mask, old_mask: posix.sigset_t
	posix.sigemptyset(&mask)
	posix.sigaddset(&mask, .SIGTERM)
	posix.sigaddset(&mask, .SIGINT)
	posix.pthread_sigmask(.BLOCK, &mask, &old_mask)
	_, cleared := sync.atomic_compare_exchange_strong(&_stop_wake_fd, fd, posix.FD(-1))
	if cleared && _stop_signals_installed {
		posix.sigaction(.SIGTERM, &_stop_old_term, nil)
		posix.sigaction(.SIGINT, &_stop_old_int, nil)
		posix.sigaction(.SIGPIPE, &_stop_old_pipe, nil)
		_stop_signals_installed = false
	}
	posix.pthread_sigmask(.SETMASK, &old_mask, nil)
}

@(private = "file")
_stop_handler :: proc "c" (sig: posix.Signal) {
	saved := posix.errno()
	core_request_stop()
	posix.errno(saved)
}

@(private)
_install_stop_signals :: proc() {
	act := posix.sigaction_t{sa_handler = _stop_handler, sa_flags = {.RESTART}}
	posix.sigemptyset(&act.sa_mask)
	posix.sigaction(.SIGTERM, &act, &_stop_old_term)
	posix.sigaction(.SIGINT, &act, &_stop_old_int)
	ign := posix.sigaction_t{sa_handler = auto_cast posix.SIG_IGN}
	posix.sigemptyset(&ign.sa_mask)
	posix.sigaction(.SIGPIPE, &ign, &_stop_old_pipe)
	_stop_signals_installed = true
}
