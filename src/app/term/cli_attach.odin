package term

// `term attach <id|name>`: the session in a new tab of Term.app, started
// when none runs (docs/SPEC.md §5.3). In a terminal, `termctl attach`.

import "core:fmt"
import cli "../cli"

app_cli_attach :: proc(args: []string) -> int {
	if len(args) != 1 do return app_cli_usage("attach")
	id, code := cli.app_session_ref_cli(args[0])
	if code != cli.EXIT_OK do return code
	_, ok, ctl_code, msg := app_send_ctl(fmt.tprintf("tab new --session %d", id))
	if !ok {
		fmt.eprintfln("term attach: %s", msg)
		return app_ctl_exit_code(ctl_code)
	}
	return cli.EXIT_OK
}
