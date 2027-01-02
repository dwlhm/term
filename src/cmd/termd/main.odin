package termd

// termd: internal headless helper (docs/TERMCTL_SPEC.md §1). Run as term-core,
// term-holder or term-history (hard links to it, see session_runtime/spawn.odin)
// it serves that tier; otherwise it serves internal helper subcommands
// (`termd bridge-stream <name>`). User-facing commands live on `termctl`.

import "core:os"

import headless "../../adapters/host/headless"
import cli "../../app/cli"
import client_feat "../../features/session_client"

main :: proc() {
	headless.register()
	if handled, code := client_feat.client_tier_main(os.args); handled do os.exit(code)
	os.exit(cli.app_cli_termd(os.args[1:]))
}
