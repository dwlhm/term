package cli

import "core:sys/posix"

// Exit codes of termctl and termd (docs/internal/TERMCTL_SPEC.md §5); term's own
// verbs use the same table.
EXIT_OK          :: 0
EXIT_ERROR       :: 1   // the operation failed
EXIT_USAGE       :: 2   // bad arguments, or no core to talk to
EXIT_TIMEOUT     :: 3   // --until / -t ran out
EXIT_EXITED      :: 4   // the session ended before the operation finished
EXIT_REJECTED    :: 5   // forbidden, busy, or not supported by the session
EXIT_INTERRUPTED :: EXIT_SIGNAL_BASE + int(posix.Signal.SIGINT) // as a shell reports ^C

// EXIT_SIGNAL_BASE + n: a child that a signal n ended, as a shell reports it.
EXIT_SIGNAL_BASE :: 128
