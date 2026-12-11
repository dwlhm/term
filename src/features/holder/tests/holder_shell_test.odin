package feature_holder_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import holder "../"
import proto "../../../../packages/session_wire"
import pty "../../../../packages/pty"

@(private = "file")
_env_last :: proc(env: []string, key: string) -> (string, bool) {
	prefix := fmt.tprintf("%s=", key)
	for i := len(env) - 1; i >= 0; i -= 1 {
		if strings.has_prefix(env[i], prefix) do return env[i][len(prefix):], true
	}
	return "", false
}

@(test)
test_shell_detect_supported_and_non_shells :: proc(t: ^testing.T) {
	testing.expect_value(t, holder.shell_detect("/bin/zsh", nil), holder.Shell_Kind.Zsh)
	testing.expect_value(t, holder.shell_detect("zsh", {"-l"}), holder.Shell_Kind.Zsh)
	testing.expect_value(t, holder.shell_detect("-zsh", {"-i"}), holder.Shell_Kind.Zsh)
	testing.expect_value(t, holder.shell_detect("/nix/store/abc-bash-5.3/bin/bash", {"-l"}), holder.Shell_Kind.Bash)
	testing.expect_value(t, holder.shell_detect("bash", {"--login"}), holder.Shell_Kind.Bash)
	testing.expect_value(t, holder.shell_detect("/opt/homebrew/bin/fish", {"-l"}), holder.Shell_Kind.Fish)

	// Non-shells and non-interactive or opt-out invocations are untouched.
	testing.expect_value(t, holder.shell_detect("/usr/bin/vim", nil), holder.Shell_Kind.None)
	testing.expect_value(t, holder.shell_detect("/bin/sh", {"-l"}), holder.Shell_Kind.None)
	testing.expect_value(t, holder.shell_detect("nu", {"-l"}), holder.Shell_Kind.None)
	testing.expect_value(t, holder.shell_detect("zsh", {"-c", "echo hi"}), holder.Shell_Kind.None)
	testing.expect_value(t, holder.shell_detect("zsh", {"-f"}), holder.Shell_Kind.None)
	testing.expect_value(t, holder.shell_detect("bash", {"-c", "echo hi"}), holder.Shell_Kind.None)
	testing.expect_value(t, holder.shell_detect("bash", {"--norc"}), holder.Shell_Kind.None)
	testing.expect_value(t, holder.shell_detect("bash", {"script.sh"}), holder.Shell_Kind.None)
	testing.expect_value(t, holder.shell_detect("fish", {"-c", "echo hi"}), holder.Shell_Kind.None)
}

@(test)
test_shell_apply_zsh_preserves_zdotdir_and_respects_clean_env :: proc(t: ^testing.T) {
	posix.setenv("ZDOTDIR", "/user/zdot", true)
	defer posix.unsetenv("ZDOTDIR")

	// Normal mode: inherits holder's ZDOTDIR into TERM_ORIG_ZDOTDIR.
	cfg := pty.Pty_Config{shell = "/bin/zsh", argv = {"-l"}}
	env := make([dynamic]string, context.temp_allocator)
	kind := holder.shell_apply(&cfg, &env, "/tmp/cache", false)
	testing.expect_value(t, kind, holder.Shell_Kind.Zsh)
	zdot, ok1 := _env_last(env[:], "ZDOTDIR")
	orig, ok2 := _env_last(env[:], "TERM_ORIG_ZDOTDIR")
	flag, ok3 := _env_last(env[:], "TERM_ORIG_ZDOTDIR_SET")
	testing.expect(t, ok1 && zdot == "/tmp/cache/zsh", "ZDOTDIR points to cache")
	testing.expect(t, ok2 && orig == "/user/zdot", "original ZDOTDIR saved")
	testing.expect(t, ok3 && flag == "1", "TERM_ORIG_ZDOTDIR_SET=1")

	// --clean-env: holder's ZDOTDIR is NOT in ENV_CLEAN_KEEP, so it must not leak into TERM_ORIG_ZDOTDIR.
	env_clean := make([dynamic]string, context.temp_allocator)
	kind2 := holder.shell_apply(&cfg, &env_clean, "/tmp/cache", true)
	testing.expect_value(t, kind2, holder.Shell_Kind.Zsh)
	_, has_orig := _env_last(env_clean[:], "TERM_ORIG_ZDOTDIR_SET")
	testing.expect(t, !has_orig, "clean-env must not leak holder ZDOTDIR")
}

@(test)
test_shell_apply_bash_init_file_and_login_flag :: proc(t: ^testing.T) {
	cfg := pty.Pty_Config{shell = "/bin/bash", argv = {"-l"}}
	env := make([dynamic]string, context.temp_allocator)
	kind := holder.shell_apply(&cfg, &env, "/tmp/cache", false)
	testing.expect_value(t, kind, holder.Shell_Kind.Bash)
	testing.expect_value(t, len(cfg.argv), 2)
	testing.expect_value(t, cfg.argv[0], "--init-file")
	testing.expect_value(t, cfg.argv[1], "/tmp/cache/bash/init.bash")
	login, ok := _env_last(env[:], "TERM_SHELL_BASH_LOGIN")
	testing.expect(t, ok && login == "1", "login flag moved to TERM_SHELL_BASH_LOGIN")

	// Non-login bash does not set TERM_SHELL_BASH_LOGIN.
	cfg2 := pty.Pty_Config{shell = "/bin/bash", argv = {"-i"}}
	env2 := make([dynamic]string, context.temp_allocator)
	_ = holder.shell_apply(&cfg2, &env2, "/tmp/cache", false)
	testing.expect_value(t, len(cfg2.argv), 3)
	testing.expect_value(t, cfg2.argv[2], "-i")
	_, has_login := _env_last(env2[:], "TERM_SHELL_BASH_LOGIN")
	testing.expect(t, !has_login, "non-login bash leaves TERM_SHELL_BASH_LOGIN unset")
}

@(test)
test_shell_apply_fish_xdg_data_dirs_and_non_shell :: proc(t: ^testing.T) {
	cfg := pty.Pty_Config{shell = "fish", argv = {"-l"}}
	env := make([dynamic]string, context.temp_allocator)
	append(&env, "XDG_DATA_DIRS=/custom/share:/usr/share")
	kind := holder.shell_apply(&cfg, &env, "/tmp/cache", false)
	testing.expect_value(t, kind, holder.Shell_Kind.Fish)
	xdg, ok1 := _env_last(env[:], "XDG_DATA_DIRS")
	orig, ok2 := _env_last(env[:], "TERM_ORIG_XDG_DATA_DIRS")
	testing.expect(t, ok1 && xdg == "/tmp/cache/fish:/custom/share:/usr/share", "fish prepends cache to XDG_DATA_DIRS")
	testing.expect(t, ok2 && orig == "/custom/share:/usr/share", "original XDG_DATA_DIRS saved")

	// Non-shell program is completely untouched.
	vim := pty.Pty_Config{shell = "vim", argv = {"notes.md"}}
	vim_env := make([dynamic]string, context.temp_allocator)
	testing.expect_value(t, holder.shell_apply(&vim, &vim_env, "/tmp/cache", false), holder.Shell_Kind.None)
	testing.expect_value(t, len(vim.argv), 1)
	testing.expect_value(t, len(vim_env), 0)
}

@(test)
test_shell_integration_opt_out_from_config :: proc(t: ^testing.T) {
	tmp := fmt.tprintf("/tmp/w35-cfg-%d.json5", posix.getpid())
	defer os.remove(tmp)

	_ = os.write_entire_file(tmp, "{ shell_integration: false }\n")
	env_off := []string{fmt.tprintf("TERM_CONFIG=%s", tmp)}
	testing.expect(t, !holder.shell_integration_enabled(env_off), "shell_integration: false disables integration")

	_ = os.write_entire_file(tmp, "{ shell_integration: true }\n")
	testing.expect(t, holder.shell_integration_enabled(env_off), "shell_integration: true enables integration")

	_ = os.write_entire_file(tmp, "{ window: { width: 1200 } }\n")
	testing.expect(t, holder.shell_integration_enabled(env_off), "omitted shell_integration defaults to true")

	// Opt-out prevents shell_maybe_inject from touching cfg/env.
	_ = os.write_entire_file(tmp, "{ shell_integration: false }\n")
	cfg := pty.Pty_Config{shell = "/bin/zsh", argv = {"-l"}}
	env := make([dynamic]string, context.temp_allocator)
	append(&env, fmt.tprintf("TERM_CONFIG=%s", tmp))
	testing.expect_value(t, holder.shell_maybe_inject(&cfg, &env, false), holder.Shell_Kind.None)
	_, has_zdot := _env_last(env[:], "ZDOTDIR")
	testing.expect(t, !has_zdot, "opt-out leaves ZDOTDIR untouched")
}

@(test)
test_shell_prepare_cache_0700_and_rejects_unsafe_dir :: proc(t: ^testing.T) {
	old_tmp, had_tmp := os.lookup_env("TMPDIR", context.temp_allocator)
	root := fmt.tprintf("/tmp/w35-cache-test-%d", posix.getpid())
	_ = os.make_directory(root)
	posix.setenv("TMPDIR", strings.clone_to_cstring(root, context.temp_allocator), true)
	defer {
		if had_tmp do posix.setenv("TMPDIR", strings.clone_to_cstring(old_tmp, context.temp_allocator), true)
		else do posix.unsetenv("TMPDIR")
	}

	buf: [256]u8
	dir, ok := holder.shell_prepare_cache(buf[:])
	testing.expect(t, ok, "shell_prepare_cache succeeds on fresh TMPDIR")
	if !ok do return

	st: posix.stat_t
	cdir := strings.clone_to_cstring(dir, context.temp_allocator)
	testing.expect(t, posix.lstat(cdir, &st) == .OK, "cache dir exists")
	testing.expect(t, st.st_mode & (posix.S_IRWXG + posix.S_IRWXO) == {}, "cache dir is 0700")
	testing.expect(t, os.is_file(fmt.tprintf("%s/zsh/.zshenv", dir)), "zsh script written")
	testing.expect(t, os.is_file(fmt.tprintf("%s/bash/init.bash", dir)), "bash script written")
	testing.expect(t, os.is_file(fmt.tprintf("%s/fish/fish/vendor_conf.d/term-shell-integration.fish", dir)), "fish script written")

	// Reject world-readable cache dir (0755).
	_ = posix.chmod(cdir, posix.S_IRWXU + {.IRGRP, .IXGRP})
	_, ok_bad := holder.shell_prepare_cache(buf[:])
	testing.expect(t, !ok_bad, "cache dir open to group is rejected")
	_ = posix.chmod(cdir, posix.S_IRWXU)
}

@(private = "file")
_send_text :: proc(c: ^Client, id: u32, text: string) {
	client_send(c, proto.MSG_INPUT, id, transmute([]u8)text)
}

@(private = "file")
_verify_bash_prompts :: proc(t: ^testing.T, c: ^Client, id: u32, bash_prog, home: string) {
	cfg_missing := fmt.tprintf("TERM_CONFIG=%s/no-cfg.json5", home)
	client_spawn(c, id, {bash_prog, "-l"}, env = {fmt.tprintf("HOME=%s", home), cfg_missing})
	_ = client_wait_output(c, id, "BPROMPT>", 3000)
	_send_text(c, id, "echo P1\n")
	_ = client_wait_output(c, id, "P1", 3000)
	_send_text(c, id, "false\n")
	_ = client_wait_output(c, id, "\x1b]133;D;1\x07", 3000)
	_send_text(c, id, "echo P3\n")
	_ = client_wait_output(c, id, "P3", 3000)
	_send_text(c, id, "exit\n")
	_ = client_wait_kind(c, proto.MSG_EXITED, id, 3000)
	out := client_output(c, id)

	testing.expectf(t, !strings.contains(out, `\[`), "%s emitted literal \\[ in prompt: %q", bash_prog, out)
	testing.expectf(t, !strings.contains(out, `\]`), "%s emitted literal \\] in prompt: %q", bash_prog, out)
	testing.expectf(t, !strings.contains(out, "\x1b]133;A\x07\x1b]133;A\x07"), "%s stacked 133;A: %q", bash_prog, out)
	testing.expectf(t, !strings.contains(out, "\x1b]133;B\x07\x1b]133;B\x07"), "%s stacked 133;B: %q", bash_prog, out)
	testing.expectf(t, strings.contains(out, "\x1b]133;A\x07BPROMPT> \x1b]133;B\x07"), "%s prompt wrapped cleanly: %q", bash_prog, out)
}

@(test)
test_bash_prompt_idempotent_no_literal_brackets :: proc(t: ^testing.T) {
	home := fmt.tprintf("/tmp/w35-bash-reg-%d", posix.getpid())
	_ = os.make_directory(home)
	prof := fmt.tprintf("%s/.bash_profile", home)
	_ = os.write_entire_file(prof, "PS1='BPROMPT> '\n")
	defer {
		os.remove(prof)
		os.remove(home)
	}

	f := fixture_start()
	c := client_connect(f.path)
	_verify_bash_prompts(t, c, 1, "bash", home)
	_verify_bash_prompts(t, c, 2, "/bin/bash", home)
	client_close(c)
	testing.expect_value(t, fixture_stop(f), 0)
}
