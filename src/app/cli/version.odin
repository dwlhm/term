package cli

import "core:fmt"
import vt "../../../packages/vt"

// print_version is what `--version` prints, the same in every binary.
print_version :: proc() -> int {
	fmt.printfln("Term %s", vt.VERSION)
	return EXIT_OK
}
