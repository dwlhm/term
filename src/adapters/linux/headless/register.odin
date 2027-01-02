#+build linux
package linux_headless

// Headless platform adapter registration for Linux.

import pty_linux "../../../../packages/pty/driver/linux"
import wait_linux "../../../../packages/wait/driver/linux"

register :: proc() {
	wait_linux.register()
	pty_linux.register()
}
