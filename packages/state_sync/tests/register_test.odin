package state_sync_tests

import wait_host "../../wait/driver/host"

@(init)
_register_wait :: proc "contextless" () {
	wait_host.register()
}
