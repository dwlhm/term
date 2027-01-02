#+build windows
package wait_host

import wait_windows "../windows"

register :: proc "contextless" () {
	wait_windows.register()
}
