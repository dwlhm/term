package term

// `term run <program | file.lua> [args…]`: run a term program.

import "core:fmt"
import "core:os"
import "core:sys/posix"
import program "../../features/program"

RUN_USAGE :: "usage: term run <program | file.lua> [args…]"

app_cli_run :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.eprintln(RUN_USAGE)
		return 2
	}
	if args[0] == "-h" || args[0] == "--help" {
		fmt.println(RUN_USAGE)
		fmt.println("\nRuns a Lua file that returns term.program{…}. A name is looked up as\n<name>.lua in ./.term/programs, then ~/.config/term/programs.\n`term run <program> --help` shows its arguments; `term program ls` lists them.")
		return 0
	}
	opts := program_run_opts()
	path, found := program.program_resolve(args[0], opts)
	if !found {
		fmt.eprintfln("term run: no program '%s' (term program ls lists them)", args[0])
		return 2
	}
	return program.program_run(path, args[1:], opts)
}

// program_run_opts: a program run from this CLI uses its terminal and directory.
program_run_opts :: proc() -> program.Run_Opts {
	cwd, _ := os.get_working_directory(context.temp_allocator)
	shell := os.get_env("SHELL", context.temp_allocator)
	session, _ := app_agent_self_id()
	exe, _ := os.get_executable_path(context.temp_allocator)
	return {
		stdin = posix.STDIN_FILENO, stdout = posix.STDOUT_FILENO, stderr = posix.STDERR_FILENO,
		cwd = cwd, home = os.get_env("HOME", context.temp_allocator),
		shell = shell if len(shell) > 0 else "/bin/sh",
		session = session,
		term = exe,
	}
}
