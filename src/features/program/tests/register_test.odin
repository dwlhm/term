package feature_program_tests

import "base:runtime"
import headless "../../../adapters/host/headless"

@(init)
_register_headless :: proc "contextless" () {
	context = runtime.default_context()
	headless.register()
}
