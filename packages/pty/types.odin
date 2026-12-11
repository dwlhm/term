package pty

// Pseudo-terminals for a process that runs programs on them: spawn a program
// on a fresh PTY, resize it, signal its foreground job, describe it, hang it
// up; and raw mode and size for the terminal this process itself runs in.
// No thread, no ring, no policy: the caller polls the master, and the
// program's environment is the caller's to compose (Pty_Config.env).

Pty_Error :: enum {
	None,
	Master_Open_Failed,
	Slave_Open_Failed,
	Fork_Failed,
	// An env entry has no '=' or an empty key: execve would pass it on as is.
	Invalid_Env,
	// The program is not found on the child's PATH, is not a regular file or
	// may not be executed: no child is made (law P7).
	Exec_Failed,
}

Pty_Config :: struct {
	// The program: an absolute or relative path, or a bare name looked up on
	// env's PATH. Empty: env's SHELL (else FALLBACK_SHELL) as a login shell.
	shell:  string,
	argv:   []string,
	cwd:    string,
	rows:   int,
	cols:   int,
	xpixel: int,
	ypixel: int,
	// The program's whole environment, one KEY=value each, passed on as given:
	// nothing of this process's own environment is added.
	env:    []string,
}
