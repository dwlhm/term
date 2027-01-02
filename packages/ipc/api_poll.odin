package ipc

// Internal helpers connecting ipc (Server, Link, Line, Client) to packages/wait.

import "core:sys/posix"
import wait "../wait"

@(private = "file")
_FD_OPS := wait.Source_Ops{
	os_handle = proc "contextless" (raw: uintptr) -> uintptr { return raw },
}

@(private)
_fd_source :: proc "contextless" (fd: posix.FD) -> wait.Source {
	if fd < 0 do return {}
	return wait.source_make(&_FD_OPS, uintptr(fd) + 1)
}

@(private)
_poll_open :: proc "contextless" (set: ^wait.Poll_Set) -> bool {
	return set != nil && set^ != {}
}

@(private)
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

@(private)
_poll_watch_fd :: proc(set: ^wait.Poll_Set, fd: posix.FD, on_ready: wait.Watch_Proc, data: rawptr, want := wait.Want{.Readable}, due_ns: i64 = 0, on_due: wait.Due_Proc = nil) -> (wait.Watch, Error) {
	if !_poll_open(set) do return 0, {kind = .Closed, reason = "poll set is not open"}
	if fd < 0 || on_ready == nil do return 0, {kind = .Bad_Opts, reason = "nothing to watch"}
	id, err := wait.watch(set, _fd_source(fd), on_ready, data, want, due_ns, on_due)
	return id, _wait_err(err)
}
