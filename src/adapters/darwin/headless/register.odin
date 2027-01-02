#+build darwin
package darwin_headless

// Headless platform adapter registration for macOS.

import pty_darwin "../../../../packages/pty/driver/darwin"
import wait_darwin "../../../../packages/wait/driver/darwin"

register :: proc() {
	wait_darwin.register()
	pty_darwin.register()
}
