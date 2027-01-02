#+build windows
package pty_windows

// Windows ConPTY + Job Object + Console TTY driver for packages/pty.

import pty "../.."

CAPS :: pty.Capabilities{
	foreground_job_info = false,
	supported_signals   = {.Int, .Term, .Hup, .Kill},
	raw_posix_signals   = false,
	pixel_size          = false,
}

@(private = "file")
_DRIVER := pty.Driver{
	caps                 = CAPS,
	spawn                = _spawn,
	wait_source          = _wait_source,
	read                 = _read,
	write                = _write,
	set_size             = _set_size,
	children_notify      = _children_notify,
	children_notify_stop = _children_notify_stop,
	signal               = _signal,
	signal_raw           = _signal_raw,
	foreground_pgid      = _foreground_pgid,
	foreground_info      = _foreground_info,
	close                = _close,
	hangup               = _hangup,
	try_reap             = _try_reap,
	child_close          = _child_close,
	tty_raw_enter        = _tty_raw_enter,
	tty_raw_exit         = _tty_raw_exit,
	tty_size             = _tty_size,
}

register :: proc() {
	pty.register(&_DRIVER)
}
