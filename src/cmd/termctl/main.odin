package termctl

// termctl: the session client (docs/SPEC.md §3). It starts a core through
// the term-core helper beside it, never as one itself.

import "core:os"

import cli "../../app/cli"

main :: proc() {
	os.exit(cli.app_cli_termctl(os.args[1:]))
}
