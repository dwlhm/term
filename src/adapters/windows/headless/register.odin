#+build windows
package windows_headless

// Headless platform adapter registration for Windows (wait + pty).

import pty_windows "../../../../packages/pty/driver/windows"
import wait_windows "../../../../packages/wait/driver/windows"

register :: proc() {
	wait_windows.register()
	pty_windows.register()
}
