package cli

// `termctl program run <file.lua | name> [args…]`: run a term program.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import program "../../features/program"
import rt "../../features/session_runtime"
import wait "../../../packages/wait"

RUN_USAGE :: "usage: termctl program run <file.lua | name> [args…]"

// TERMCTL_BIN: termctl's file, beside term and termd (bin/, Contents/MacOS).
TERMCTL_BIN :: rt.TERMCTL_HELPER

// termctl_exe: the termctl beside the running binary; "" when there is none.
termctl_exe :: proc() -> string {
	exe, _ := os.get_executable_path(context.temp_allocator)
	if exe == "" do return ""
	sibling, err := filepath.join({filepath.dir(exe), TERMCTL_BIN}, context.temp_allocator)
	return sibling if err == nil && os.exists(sibling) else ""
}

app_cli_run :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.eprintln(RUN_USAGE)
		return EXIT_USAGE
	}
	if args[0] == "-h" || args[0] == "--help" {
		fmt.println(RUN_USAGE)
		fmt.println("\nRuns a Lua file that returns term.define{…}. A name is looked up as\n<name>.lua in ./.term/programs, then ~/.config/term/programs.\n`termctl program run <name> --help` shows its arguments; `termctl program ls` lists them.")
		return EXIT_OK
	}
	opts := program_run_opts()
	path, found := program.program_resolve(args[0], opts)
	if !found {
		fmt.eprintfln("termctl program run: no program '%s' (termctl program ls lists them)", args[0])
		return EXIT_USAGE
	}
	return program.program_run(path, args[1:], opts)
}

// program_run_opts: a program run from this CLI uses its terminal and directory.
program_run_opts :: proc() -> program.Run_Opts {
	cwd, _ := os.get_working_directory(context.temp_allocator)
	shell := os.get_env("SHELL", context.temp_allocator)
	session, _ := app_agent_self_id()
	ctl := termctl_exe()
	if ctl == "" do ctl, _ = os.get_executable_path(context.temp_allocator)
	return {
		stdin = wait.std_stream(.In), stdout = wait.std_stream(.Out), stderr = wait.std_stream(.Err),
		cwd = cwd, home = os.get_env("HOME", context.temp_allocator),
		shell = shell if len(shell) > 0 else "/bin/sh",
		session = session,
		term = ctl,
	}
}
