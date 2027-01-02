package cli

// `termctl <id|name|.> attach` and `termctl new -a`: this terminal shows the
// session, as `docker attach` does, until Enter then `~.` detaches
// (docs/internal/TERMCTL_SPEC.md §3.2). No Term.app is needed.

import "core:fmt"
import client_vt "../../features/client_vt"
import plat_ipc "../../../packages/ipc"
import wait "../../../packages/wait"

// app_cli_attach: `termctl <id|name|.> attach` on the terminal in_s/out_s.
// The terminal is checked first: without one no core is reached.
app_cli_attach :: proc(ref: string, args: []string, in_s, out_s: wait.Stream) -> int {
	if len(args) != 0 do return app_session_usage("attach")
	if !wait.stream_is_tty(in_s) do return attach_exit(.No_Terminal, {}, 0)
	id, code := app_session_ref_cli(ref)
	if code != EXIT_OK do return code
	end, err := client_vt.client_vt_run(id, in_s, out_s)
	return attach_exit(end, err, id)
}

// attach_exit says why an attach to session id ended; the exit code.
attach_exit :: proc(end: client_vt.End, err: plat_ipc.Error, id: u32) -> int {
	if end == .Open_Failed do return app_fail(err)
	if end == .Detached {
		fmt.eprintfln("termctl: detached from session %d", id)
	} else {
		fmt.eprintfln("termctl: %s", client_vt.end_text(end))
	}
	switch end {
	case .Detached, .Terminal_Gone:  return EXIT_OK
	case .Session_Ended:             return EXIT_EXITED
	case .No_Terminal:               return EXIT_USAGE
	case .Not_Served:                return EXIT_REJECTED
	case .Core_Gone, .Stream_Broken, .Open_Failed:
	}
	return EXIT_ERROR
}
