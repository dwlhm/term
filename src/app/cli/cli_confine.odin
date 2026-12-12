package cli

// A confined session's contract from the command line: a term.contract file
// (--contract), --allow specs, or both (their intersection). `termctl new`
// sends it with CREATE; the core cuts it by what the caller has.

import "core:fmt"
import program "../../features/program"
import proto "../../../packages/session_wire"

// confine_resolve: the contract of path and allow (either may be empty, not
// both); code is EXIT_OK or the exit code after the error was printed.
confine_resolve :: proc(verb, path: string, allow: []string) -> (c: proto.Contract, code: int) {
	if len(path) == 0 && len(allow) == 0 {
		fmt.eprintfln("termctl %s: a contract needs --contract or --allow", verb)
		return {}, EXIT_USAGE
	}
	if len(path) > 0 {
		loaded := program.contract_load(path)
		if !loaded.ok {
			app_cli_check_error(path, loaded.err)
			return {}, EXIT_USAGE
		}
		c = loaded.contract
	}
	if len(allow) > 0 {
		allowed := program.contract_eval(guest_allow_source(allow), "@--allow")
		if !allowed.ok {
			app_cli_check_error("--allow", allowed.err)
			return {}, EXIT_USAGE
		}
		c = allowed.contract if len(path) == 0 else proto.contract_intersect(c, allowed.contract, .Local)
	}
	return c, EXIT_OK
}
