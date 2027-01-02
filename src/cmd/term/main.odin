package term_cmd

// term: GUI application entrypoint. Registers platform adapters before
// entering src/app/term.

import headless "../../adapters/host/headless"
import app_term "../../app/term"

main :: proc() {
	headless.register()
	app_term.run()
}
