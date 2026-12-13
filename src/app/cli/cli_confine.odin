package cli

// A confined session's contract from the command line: a `term.define{...}`
// file (`--contract`). `termctl new` sends it with CREATE; the core cuts it
// by what the caller has (monotonic NARROW).

import "core:fmt"
import program "../../features/program"
import proto "../../../packages/session_wire"

// confine_resolve loads path as a `term.define` contract and returns its
// parsed Contract and optional `name` field (for default `--as`).
confine_resolve :: proc(verb, path: string) -> (c: proto.Contract, name: string, code: int) {
	if len(path) == 0 {
		fmt.eprintfln("termctl %s: --contract requires a Lua file", verb)
		return {}, "", EXIT_USAGE
	}
	loaded := program.contract_load(path)
	if !loaded.ok {
		app_cli_check_error(path, loaded.err)
		return {}, "", EXIT_USAGE
	}
	if !loaded.has_allow {
		fmt.eprintfln("termctl %s: %s has no 'allow' block", verb, path)
		return {}, "", EXIT_USAGE
	}
	return loaded.contract, loaded.name, EXIT_OK
}
