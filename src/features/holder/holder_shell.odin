package feature_holder

// Auto shell integration for zsh, bash, and fish (OSC 133 + OSC 7).
// Detects interactive shells at spawn, respects config shell_integration=false,
// --clean-env, and leaves non-shell programs untouched.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import pty "../../../packages/pty"

Shell_Kind :: enum u8 {
	None,
	Zsh,
	Bash,
	Fish,
}

// shell_detect returns the supported interactive shell kind for prog + argv,
// or .None for non-shells and non-interactive / opt-out invocations.
shell_detect :: proc(prog: string, argv: []string) -> Shell_Kind {
	if !_is_interactive_args(argv) do return .None
	switch _shell_basename(prog) {
	case "zsh":  return .Zsh
	case "bash": return .Bash
	case "fish": return .Fish
	}
	return .None
}

// shell_integration_enabled reads shell_integration from Term's config file
// (default true when absent or unreadable).
shell_integration_enabled :: proc(extra_env: []string) -> bool {
	path, ok := _config_path(extra_env)
	if !ok do return true
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil || len(data) == 0 do return true
	cfg := struct {
		shell_integration: bool `json:"shell_integration"`,
	}{shell_integration = true}
	if json.unmarshal(data, &cfg, spec = .JSON5, allocator = context.temp_allocator) != nil {
		return true
	}
	return cfg.shell_integration
}

// shell_maybe_inject prepares the cache dir and injects shell integration
// only when the spawned command is a supported interactive shell and config
// has not opted out.
shell_maybe_inject :: proc(cfg: ^pty.Pty_Config, env: ^[dynamic]string, clean_env: bool) -> Shell_Kind {
	prog := _effective_prog(cfg.shell, env[:])
	if shell_detect(prog, cfg.argv) == .None do return .None
	if !shell_integration_enabled(env[:]) do return .None
	cache_buf: [256]u8
	cache_dir, ok := shell_prepare_cache(cache_buf[:])
	if !ok do return .None
	return shell_apply(cfg, env, cache_dir, clean_env)
}

// shell_apply injects shell integration env/argv for supported interactive
// shells into cfg and env, using temp_allocator for new strings/slices.
shell_apply :: proc(cfg: ^pty.Pty_Config, env: ^[dynamic]string, cache_dir: string, clean_env: bool) -> Shell_Kind {
	prog := _effective_prog(cfg.shell, env[:])
	kind := shell_detect(prog, cfg.argv)
	switch kind {
	case .None:
		return .None
	case .Zsh:
		_apply_zsh(env, cache_dir, clean_env)
	case .Bash:
		_apply_bash(cfg, env, prog, cache_dir)
	case .Fish:
		_apply_fish(env, cache_dir)
	}
	return kind
}

@(private = "file")
_apply_zsh :: proc(env: ^[dynamic]string, cache_dir: string, clean_env: bool) {
	if orig, ok := _lookup_env("ZDOTDIR", env[:], !clean_env); ok {
		append(env, fmt.tprintf("TERM_ORIG_ZDOTDIR=%s", orig))
		append(env, "TERM_ORIG_ZDOTDIR_SET=1")
	}
	append(env, fmt.tprintf("ZDOTDIR=%s/zsh", cache_dir))
}

@(private = "file")
_apply_bash :: proc(cfg: ^pty.Pty_Config, env: ^[dynamic]string, prog, cache_dir: string) {
	is_login := len(cfg.shell) == 0
	if is_login do cfg.shell = prog
	args := make([dynamic]string, 0, len(cfg.argv) + 2, context.temp_allocator)
	append(&args, "--init-file", fmt.tprintf("%s/bash/init.bash", cache_dir))
	for a in cfg.argv {
		switch a {
		case "-l", "--login":
			is_login = true
		case "-li", "-il":
			is_login = true
			append(&args, "-i")
		case:
			append(&args, a)
		}
	}
	cfg.argv = args[:]
	if is_login do append(env, "TERM_SHELL_BASH_LOGIN=1")
}

@(private = "file")
_apply_fish :: proc(env: ^[dynamic]string, cache_dir: string) {
	fish_dir := fmt.tprintf("%s/fish", cache_dir)
	if orig, ok := _lookup_env("XDG_DATA_DIRS", env[:], true); ok && len(orig) > 0 {
		append(env, fmt.tprintf("TERM_ORIG_XDG_DATA_DIRS=%s", orig))
		append(env, "TERM_ORIG_XDG_DATA_DIRS_SET=1")
		append(env, fmt.tprintf("XDG_DATA_DIRS=%s:%s", fish_dir, orig))
		return
	}
	append(env, fmt.tprintf("XDG_DATA_DIRS=%s:/usr/local/share:/usr/share", fish_dir))
}

@(private = "file")
_shell_basename :: proc(prog: string) -> string {
	base := prog
	if slash := strings.last_index_byte(base, '/'); slash >= 0 do base = base[slash + 1:]
	if len(base) > 0 && base[0] == '-' do base = base[1:]
	return base
}

@(private = "file")
_effective_prog :: proc(shell: string, extra_env: []string) -> string {
	if len(shell) > 0 do return shell
	if s, ok := _lookup_env("SHELL", extra_env, true); ok && len(s) > 0 do return s
	return "/bin/sh"
}

@(private = "file")
_is_interactive_args :: proc(argv: []string) -> bool {
	for a in argv {
		if len(a) == 0 || a[0] != '-' do return false
		switch a {
		case "-l", "-i", "-li", "-il", "--login", "--interactive":
			continue
		case:
			return false
		}
	}
	return true
}

@(private = "file")
_lookup_env :: proc(key: string, extra_env: []string, fallback_proc: bool) -> (val: string, ok: bool) {
	prefix := fmt.tprintf("%s=", key)
	for i := len(extra_env) - 1; i >= 0; i -= 1 {
		if strings.has_prefix(extra_env[i], prefix) do return extra_env[i][len(prefix):], true
	}
	if !fallback_proc do return "", false
	v, found := os.lookup_env(key, context.temp_allocator)
	return v, found
}

@(private = "file")
_config_path :: proc(extra_env: []string) -> (string, bool) {
	if p, ok := _lookup_env("TERM_CONFIG", extra_env, true); ok && len(p) > 0 && os.is_file(p) {
		return p, true
	}
	if xdg, ok := _lookup_env("XDG_CONFIG_HOME", extra_env, true); ok && len(xdg) > 0 {
		if p, found := _config_in_dir(fmt.tprintf("%s/term", xdg)); found do return p, true
	}
	if home, ok := _lookup_env("HOME", extra_env, true); ok && len(home) > 0 {
		if p, found := _config_in_dir(fmt.tprintf("%s/.config/term", home)); found do return p, true
		if p, found := _config_in_dir(fmt.tprintf("%s/.term", home)); found do return p, true
	}
	return "", false
}

@(private = "file")
_config_in_dir :: proc(dir: string) -> (string, bool) {
	for name in ([?]string{"config.json5", "config.json"}) {
		p := fmt.tprintf("%s/%s", dir, name)
		if os.is_file(p) do return p, true
	}
	return "", false
}
