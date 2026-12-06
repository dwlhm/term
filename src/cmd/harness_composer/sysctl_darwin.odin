#+build darwin
package main

// sysctlbyname for the macOS branch of get_bench_environment. core:sys/unix
// is imported only here, so the package vets clean on other targets.

import "core:sys/unix"

darwin_sysctlbyname :: proc "contextless" (name: cstring, val: ^$T) -> (ok: bool) {
	return unix.sysctlbyname(name, val)
}
