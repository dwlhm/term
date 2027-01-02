package ipc

// Poll_Set: thin transitional aliases and fd wrappers over packages/wait.
// Callers in holder and session_core move to packages/wait directly in
// Slices 2e-2f, after which these aliases are removed in 2g.

import "core:sys/posix"
import wait "../wait"

Poll_Set :: wait.Poll_Set
Fd_Event :: wait.Event
Ended_Reason :: wait.Ended_Reason
Watch_Proc :: wait.Watch_Proc
Due_Proc :: wait.Due_Proc
Fd_Watch :: wait.Watch
Fd_Want :: wait.Want

@(private = "file")
_FD_OPS := wait.Source_Ops{
	os_handle = proc "contextless" (raw: uintptr) -> uintptr { return raw },
}

@(private)
_poll_open :: proc "contextless" (set: ^Poll_Set) -> bool {
	return set != nil && set^ != {}
}

@(private = "file")
_wait_err :: proc(err: wait.Error) -> Error {
	switch err {
	case .None:        return {}
	case .Bad_Opts:    return {kind = .Bad_Opts, reason = "poll set options invalid"}
	case .Closed:      return {kind = .Closed, reason = "poll set is not open"}
	case .Busy:        return {kind = .Busy, reason = "poll set is full"}
	case .System:      return {kind = .Start_Failed, reason = "cannot create the poll backend"}
	case .Unsupported: return {kind = .Start_Failed, reason = "wait driver is not registered"}
	}
	return {kind = .Start_Failed, reason = "poll set error"}
}

poll_set_init :: proc(set: ^Poll_Set, capacity: int) -> Error {
	return _wait_err(wait.init(set, capacity))
}

poll_set_destroy :: proc(set: ^Poll_Set) {
	wait.destroy(set)
}

poll_set_wait :: proc(set: ^Poll_Set, due_ns: i64) {
	wait.wait(set, due_ns)
}

poll_set_poke :: proc "contextless" (set: ^Poll_Set) {
	wait.poke(set)
}

poll_set_wake_fd :: proc "contextless" (set: ^Poll_Set) -> posix.FD {
	tok := wait.wake_token(set)
	if tok._raw == 0 do return -1
	return posix.FD(tok._raw - 1)
}

poll_set_poke_fd :: proc "contextless" (fd: posix.FD) {
	if fd < 0 do return
	wait.wake_signal({_raw = uintptr(fd) + 1})
}

poll_set_woken :: proc(set: ^Poll_Set) -> bool {
	return wait.woken(set)
}

poll_set_watch :: proc(set: ^Poll_Set, fd: posix.FD, on_ready: Watch_Proc, data: rawptr, want := Fd_Want{.Readable}, due_ns: i64 = 0, on_due: Due_Proc = nil) -> (Fd_Watch, Error) {
	if !_poll_open(set) do return 0, {kind = .Closed, reason = "poll set is not open"}
	if fd < 0 || on_ready == nil do return 0, {kind = .Bad_Opts, reason = "nothing to watch"}
	id, err := wait.watch(set, wait.source_make(&_FD_OPS, uintptr(fd) + 1), on_ready, data, want, due_ns, on_due)
	return id, _wait_err(err)
}

poll_set_due :: proc(set: ^Poll_Set, id: Fd_Watch, due_ns: i64) {
	wait.set_due(set, id, due_ns)
}

poll_set_want :: proc(set: ^Poll_Set, id: Fd_Watch, want: Fd_Want) {
	wait.set_want(set, id, want)
}

poll_set_unwatch :: proc(set: ^Poll_Set, id: Fd_Watch) {
	wait.unwatch(set, id)
}
