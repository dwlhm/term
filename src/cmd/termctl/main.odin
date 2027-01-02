package termctl

// termctl: the session client (docs/internal/SPEC.md §3, docs/internal/TERMCTL_SPEC.md). It starts a core through
// the term-core helper beside it, never as one itself.

import "core:os"

import headless "../../adapters/host/headless"
import cli "../../app/cli"

main :: proc() {
	headless.register()
	os.exit(cli.app_cli_termctl(os.args[1:]))
}
