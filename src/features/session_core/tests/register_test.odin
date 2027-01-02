package feature_session_core_tests

import "base:runtime"
import headless "../../../adapters/host/headless"

@(init)
_register_adapters :: proc "contextless" () {
	context = runtime.default_context()
	headless.register()
}
