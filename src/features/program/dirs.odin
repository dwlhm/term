package feature_program

// Where programs are found: `termctl run <name>` looks for <name>.lua in the
// project (./.term/programs), then the user's (~/.config/term/programs, or
// $XDG_CONFIG_HOME/term/programs); a path (with a / or ending in .lua) is
// used as it is. require looks in the program's own directory first.

import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import rt "../session_runtime"

// program_dirs: the program's own directory (when given), then the program
// directories (temp allocator).
program_dirs :: proc(opts: Run_Opts, own := "") -> []string {
	dirs := make([dynamic]string, 0, 3, context.temp_allocator)
	if len(own) > 0 do append(&dirs, own)
	append(&dirs, filepath.join({opts.cwd, ".term", "programs"}, context.temp_allocator) or_else "")
	if config := os.get_env("XDG_CONFIG_HOME", context.temp_allocator); len(config) > 0 {
		append(&dirs, filepath.join({config, rt.APP_NAME, "programs"}, context.temp_allocator) or_else "")
	} else {
		append(&dirs, filepath.join({opts.home, ".config", rt.APP_NAME, "programs"}, context.temp_allocator) or_else "")
	}
	return dirs[:]
}

// program_resolve: the file `termctl run target` runs (temp allocator).
program_resolve :: proc(target: string, opts: Run_Opts) -> (path: string, ok: bool) {
	if strings.contains_rune(target, '/') || strings.has_suffix(target, ".lua") {
		return program_path(&Program{opts = opts}, target), true
	}
	for dir in program_dirs(opts) {
		p := filepath.join({dir, strings.concatenate({target, ".lua"}, context.temp_allocator)}, context.temp_allocator) or_else ""
		if os.exists(p) do return p, true
	}
	return "", false
}

Program_Entry :: struct {
	name, path: string,
}

// program_list: every <name>.lua in the program directories, the first of a
// name only, sorted by name (temp allocator).
program_list :: proc(opts: Run_Opts) -> []Program_Entry {
	out := make([dynamic]Program_Entry, context.temp_allocator)
	for dir in program_dirs(opts) {
		entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
		if err != nil do continue
		for e in entries {
			if e.type == .Directory || !strings.has_suffix(e.name, ".lua") do continue
			name := strings.trim_suffix(e.name, ".lua")
			seen := false
			for x in out do if x.name == name do seen = true
			if !seen do append(&out, Program_Entry{name = name, path = e.fullpath})
		}
	}
	slice.sort_by(out[:], proc(a, b: Program_Entry) -> bool { return a.name < b.name })
	return out[:]
}
