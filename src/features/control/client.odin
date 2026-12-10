package feature_control

// Client side of ctl.sock: one request line to the running Term.app.

import "core:time"

import ipc "../../../packages/ipc"

// A ctl.sock that sheds load answers ipc.LINE_BUSY_REPLY without reading the
// line; control_request tries again this many times, the wait doubling.
REQUEST_BUSY_TRIES   :: 5
REQUEST_BUSY_BACKOFF :: 25 * time.Millisecond

// control_request is ipc.line_call that waits out a busy ctl.sock.
control_request :: proc(at: ipc.Endpoint, line: string, out: []u8) -> (reply: string, err: ipc.Error) {
	backoff := REQUEST_BUSY_BACKOFF
	for attempt in 0 ..< REQUEST_BUSY_TRIES {
		reply, err = ipc.line_call(at, line, out)
		if err.kind != .None || reply != ipc.LINE_BUSY_REPLY || attempt == REQUEST_BUSY_TRIES - 1 do return
		time.sleep(backoff)
		backoff *= 2
	}
	return
}
