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
	holder.shell_apply_bash(&cfg, &env, "/bin/bash", "/tmp/cache", false, .Init_File)
	testing.expect_value(t, len(cfg.argv), 2)
	testing.expect_value(t, cfg.argv[0], "--init-file")
	testing.expect_value(t, cfg.argv[1], "/tmp/cache/bash/init.bash")
	login, ok := _env_last(env[:], "TERM_SHELL_BASH_LOGIN")
	testing.expect(t, ok && login == "1", "login flag moved to TERM_SHELL_BASH_LOGIN")
	_, posix_flag := _env_last(env[:], "TERM_BASH_POSIX_START")
	_, env_set := _env_last(env[:], "ENV")
	testing.expect(t, !posix_flag && !env_set, "--init-file start leaves ENV alone")

	// Non-login bash does not set TERM_SHELL_BASH_LOGIN.
	cfg2 := pty.Pty_Config{shell = "/bin/bash", argv = {"-i"}}
	env2 := make([dynamic]string, context.temp_allocator)
	holder.shell_apply_bash(&cfg2, &env2, "/bin/bash", "/tmp/cache", false, .Init_File)
	testing.expect_value(t, len(cfg2.argv), 3)
	testing.expect_value(t, cfg2.argv[2], "-i")
	_, has_login := _env_last(env2[:], "TERM_SHELL_BASH_LOGIN")
	testing.expect(t, !has_login, "non-login bash leaves TERM_SHELL_BASH_LOGIN unset")

	// shell_apply picks the start for this OS.
	cfg3 := pty.Pty_Config{shell = "/bin/bash", argv = {"-l"}}
	env3 := make([dynamic]string, context.temp_allocator)
	testing.expect_value(t, holder.shell_apply(&cfg3, &env3, "/tmp/cache", false), holder.Shell_Kind.Bash)
	want := "--posix" if holder.BASH_START == .Posix_Env else "--init-file"
	testing.expect_value(t, cfg3.argv[0], want)
}

@(test)
test_shell_apply_bash_posix_env :: proc(t: ^testing.T) {
	posix.setenv("ENV", "/user/env.sh", true)
	posix.setenv("HISTFILE", "/user/hist", true)
	posix.unsetenv("MAILCHECK")
	defer {
		posix.unsetenv("ENV")
		posix.unsetenv("HISTFILE")
	}

	cfg := pty.Pty_Config{shell = "/bin/bash", argv = {"-l"}}
	env := make([dynamic]string, context.temp_allocator)
	holder.shell_apply_bash(&cfg, &env, "/bin/bash", "/tmp/cache", false, .Posix_Env)
	testing.expect_value(t, len(cfg.argv), 1)
	testing.expect_value(t, cfg.argv[0], "--posix")
	login, ok := _env_last(env[:], "TERM_SHELL_BASH_LOGIN")
	testing.expect(t, ok && login == "1", "login flag moved to TERM_SHELL_BASH_LOGIN")
	flag, ok_flag := _env_last(env[:], "TERM_BASH_POSIX_START")
	testing.expect(t, ok_flag && flag == "1", "init.bash is told it runs in posix mode")
	init_env, ok_env := _env_last(env[:], "ENV")
	testing.expect(t, ok_env && init_env == "/tmp/cache/bash/init.bash", "ENV names init.bash")
	orig, ok_orig := _env_last(env[:], "TERM_ORIG_ENV")
	_, ok_set := _env_last(env[:], "TERM_ORIG_ENV_SET")
	testing.expect(t, ok_orig && ok_set && orig == "/user/env.sh", "user ENV saved for init.bash")
	reset, ok_reset := _env_last(env[:], "TERM_BASH_RESET")
	testing.expect(t, ok_reset && reset == "MAILCHECK", "only variables absent from env are reset")

	// --clean-env: the holder's ENV and HISTFILE do not count, and bash
	// expands ENV like a double-quoted word, so the path is escaped.
	cfg2 := pty.Pty_Config{shell = "/bin/bash", argv = {"-i"}}
	env2 := make([dynamic]string, context.temp_allocator)
	holder.shell_apply_bash(&cfg2, &env2, "/bin/bash", `/tmp/a$b`+"`c`"+`"d\e`, true, .Posix_Env)
	testing.expect_value(t, len(cfg2.argv), 2)
	_, leaked := _env_last(env2[:], "TERM_ORIG_ENV")
	testing.expect(t, !leaked, "clean-env must not leak holder ENV")
	esc, _ := _env_last(env2[:], "ENV")
	testing.expect_value(t, esc, `/tmp/a\$b\`+"`c\\`"+`\"d\\e/bash/init.bash`)
	reset2, _ := _env_last(env2[:], "TERM_BASH_RESET")
	testing.expect_value(t, reset2, "HISTFILE MAILCHECK")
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

// A user PROMPT_COMMAND that ends in "; " (separator plus blanks) must be
// wrapped without an empty command between the separators.
@(test)
test_bash_prompt_command_trailing_separator :: proc(t: ^testing.T) {
	home := fmt.tprintf("/tmp/w35-bash-pc-%d", posix.getpid())
	_ = os.make_directory(home)
	prof := fmt.tprintf("%s/.bash_profile", home)
	_ = os.write_entire_file(prof, "PS1='BPROMPT> '\nPROMPT_COMMAND='echo PC_RAN;  '\n")
	defer {
		os.remove(prof)
		os.remove(home)
	}

	f := fixture_start()
	c := client_connect(f.path)
	cfg_missing := fmt.tprintf("TERM_CONFIG=%s/no-cfg.json5", home)
	client_spawn(c, 1, {"bash", "-l"}, env = {fmt.tprintf("HOME=%s", home), cfg_missing})
	_ = client_wait_output(c, 1, "BPROMPT>", 3000)
	_send_text(c, 1, "exit\n")
	_ = client_wait_kind(c, proto.MSG_EXITED, 1, 3000)
	out := client_output(c, 1)

	testing.expectf(t, !strings.contains(out, "syntax error"), "PROMPT_COMMAND wrap broke: %q", out)
	testing.expectf(t, strings.contains(out, "PC_RAN"), "user PROMPT_COMMAND did not run: %q", out)
	testing.expectf(t, strings.contains(out, "\x1b]133;A\x07BPROMPT> \x1b]133;B\x07"), "prompt not wrapped: %q", out)
	client_close(c)
	testing.expect_value(t, fixture_stop(f), 0)
}

// An exported user PROMPT_COMMAND must not carry the wrapped value, which
// names Term's functions, into child shells that do not define them.
@(test)
test_bash_prompt_command_not_exported_to_children :: proc(t: ^testing.T) {
	home := fmt.tprintf("/tmp/w35-bash-pcx-%d", posix.getpid())
	_ = os.make_directory(home)
	prof := fmt.tprintf("%s/.bash_profile", home)
	_ = os.write_entire_file(prof, "PS1='BPROMPT> '\nexport PROMPT_COMMAND='echo PC_RAN; '\n")
	defer {
		os.remove(prof)
		os.remove(home)
	}

	f := fixture_start()
	c := client_connect(f.path)
	cfg_missing := fmt.tprintf("TERM_CONFIG=%s/no-cfg.json5", home)
	client_spawn(c, 1, {"bash", "-l"}, env = {fmt.tprintf("HOME=%s", home), cfg_missing})
	_ = client_wait_output(c, 1, "BPROMPT>", 3000)
	// Markers are computed so the echoed command line cannot match them.
	_send_text(c, 1, "printenv PROMPT_COMMAND; echo ENV_$((1+1))\n")
	testing.expect(t, client_wait_output(c, 1, "ENV_2", 3000), "printenv did not finish")
	// A nested interactive bash runs whatever PROMPT_COMMAND it inherits.
	_send_text(c, 1, "PS1='NEST''ED> ' bash --norc -i\n")
	testing.expect(t, client_wait_output(c, 1, "NESTED>", 3000), "nested bash showed no prompt")
	_send_text(c, 1, "exit\n")
	_send_text(c, 1, "echo BACK_$((2+1))\n")
	testing.expect(t, client_wait_output(c, 1, "BACK_3", 3000), "outer bash did not resume")
	_send_text(c, 1, "exit\n")
	_ = client_wait_kind(c, proto.MSG_EXITED, 1, 3000)
	out := client_output(c, 1)

	testing.expectf(t, strings.contains(out, "PC_RAN"), "user PROMPT_COMMAND did not run: %q", out)
	testing.expectf(t, !strings.contains(out, "__term_precmd"), "wrapped PROMPT_COMMAND leaked to a child: %q", out)
	client_close(c)
	testing.expect_value(t, fixture_stop(f), 0)
}

// Ubuntu's /etc/bash.bashrc prepends to and exports PROMPT_COMMAND in every
// interactive bash; a nested bash that runs it again must not stack Term's
// wrapper or meet an empty command.
@(test)
test_bash_prompt_command_prepend_in_bashrc :: proc(t: ^testing.T) {
	home := fmt.tprintf("/tmp/w35-bash-pcu-%d", posix.getpid())
	_ = os.make_directory(home)
	prof := fmt.tprintf("%s/.bash_profile", home)
	rc := fmt.tprintf("%s/.bashrc", home)
	_ = os.write_entire_file(prof, "PS1='BPROMPT> '\n. ~/.bashrc\n")
	// Ubuntu's /etc/bash.bashrc overwrites PS1 on every interactive bash; set
	// PS1 from INNER_PS1 inside ~/.bashrc (which runs after /etc/bash.bashrc).
	_ = os.write_entire_file(rc, "export PROMPT_COMMAND=\"history -a; $PROMPT_COMMAND\"\n[ -n \"$INNER_PS1\" ] && PS1=\"$INNER_PS1\"\n")
	defer {
		os.remove(prof)
		os.remove(rc)
		os.remove(home)
	}

	f := fixture_start()
	c := client_connect(f.path)
	cfg_missing := fmt.tprintf("TERM_CONFIG=%s/no-cfg.json5", home)
	client_spawn(c, 1, {"bash", "-l"}, env = {fmt.tprintf("HOME=%s", home), cfg_missing})
	_ = client_wait_output(c, 1, "BPROMPT>", 3000)
	_send_text(c, 1, "INNER_PS1='NEST''ED> ' bash -i\n")
	testing.expect(t, client_wait_output(c, 1, "NESTED>", 3000), "nested bash showed no prompt")
	_send_text(c, 1, "echo \"PC=[$PROMPT_COMMAND]\"; echo IN_$((3+1))\n")
	testing.expect(t, client_wait_output(c, 1, "IN_4", 3000), "nested bash did not run the command")
	_send_text(c, 1, "exit\n")
	_send_text(c, 1, "echo BACK_$((2+1))\n")
	testing.expect(t, client_wait_output(c, 1, "BACK_3", 3000), "outer bash did not resume")
	_send_text(c, 1, "exit\n")
	_ = client_wait_kind(c, proto.MSG_EXITED, 1, 3000)
	out := client_output(c, 1)

	testing.expectf(t, !strings.contains(out, "syntax error"), "PROMPT_COMMAND broke: %q", out)
	testing.expectf(t, strings.contains(out, "PC=[history -a; ]"), "nested bash inherited a PROMPT_COMMAND: %q", out)
	client_close(c)
	testing.expect_value(t, fixture_stop(f), 0)
}

// However Term starts bash (holder_shell.odin Bash_Start), once init.bash ran
// the shell must look like one bash started itself in the same mode: same
// options, same defaults, and the user's ENV.
@(private = "file")
_verify_bash_state_matches_plain :: proc(t: ^testing.T, c: ^Client, id: u32, bash_prog, home: string, login: bool) {
	cfg_missing := fmt.tprintf("TERM_CONFIG=%s/no-cfg.json5", home)
	mode_arg := "-l" if login else "-i"
	client_spawn(c, id, {bash_prog, mode_arg}, env = {fmt.tprintf("HOME=%s", home), cfg_missing, "ENV=/user/env.sh"})
	testing.expect(t, client_wait_output(c, id, "BPROMPT>", 3000), "outer bash showed no prompt")
	_send_text(c, id, fmt.tprintf("source ~/probe.sh > ~/outer-%d.txt; echo OUT_$((%d+1))\n", id, id))
	testing.expect(t, client_wait_output(c, id, fmt.tprintf("OUT_%d", id + 1), 3000), "outer probe did not finish")
	// The reference: the same binary, started by bash itself in the same mode.
	_send_text(c, id, "\"$BASH\" --login -i\n" if login else "\"$BASH\" -i\n")
	_send_text(c, id, fmt.tprintf("source ~/probe.sh > ~/inner-%d.txt; exit\n", id))
	_send_text(c, id, fmt.tprintf("echo IN_$((%d+2))\n", id))
	testing.expect(t, client_wait_output(c, id, fmt.tprintf("IN_%d", id + 2), 3000), "inner probe did not finish")
	_send_text(c, id, "exit\n")
	_ = client_wait_kind(c, proto.MSG_EXITED, id, 3000)

	outer, _ := os.read_entire_file(fmt.tprintf("%s/outer-%d.txt", home, id), context.temp_allocator)
	inner, _ := os.read_entire_file(fmt.tprintf("%s/inner-%d.txt", home, id), context.temp_allocator)
	defer {
		os.remove(fmt.tprintf("%s/outer-%d.txt", home, id))
		os.remove(fmt.tprintf("%s/inner-%d.txt", home, id))
	}
	testing.expectf(t, len(outer) > 0, "%s %s: outer probe empty", bash_prog, mode_arg)
	testing.expectf(t, strings.contains(string(outer), "ENV=/user/env.sh exported"), "%s %s: user ENV not restored: %s", bash_prog, mode_arg, outer)
	testing.expectf(t, string(outer) == string(inner), "%s %s: state differs from bash's own start\nterm:\n%s\nplain:\n%s", bash_prog, mode_arg, outer, inner)
}

@(test)
test_bash_start_matches_plain_bash :: proc(t: ^testing.T) {
	home := fmt.tprintf("/tmp/w35-bash-start-%d", posix.getpid())
	_ = os.make_directory(home)
	files := [?]string{
		fmt.tprintf("%s/.bash_profile", home),
		fmt.tprintf("%s/.bashrc", home),
		fmt.tprintf("%s/probe.sh", home),
	}
	_ = os.write_entire_file(files[0], "PS1='BPROMPT> '\n")
	_ = os.write_entire_file(files[1], "PS1='BPROMPT> '\n")
	// login_shell is the one option that tells the two apart by design.
	_ = os.write_entire_file(files[2], `shopt -p | grep -v ' login_shell$'
set +o
echo "HISTFILE=${HISTFILE-unset} MAILCHECK=${MAILCHECK-unset} POSIXLY_CORRECT=${POSIXLY_CORRECT-unset}"
printenv ENV >/dev/null && echo "ENV=$ENV exported" || echo "ENV=${ENV-unset} not exported"
`)
	defer {
		for f in files do os.remove(f)
		os.remove(home)
	}

	f := fixture_start()
	c := client_connect(f.path)
	id: u32 = 1
	for prog in ([?]string{"bash", "/bin/bash"}) {
		for login in ([?]bool{true, false}) {
			_verify_bash_state_matches_plain(t, c, id, prog, home, login)
			id += 10
		}
	}
	client_close(c)
	testing.expect_value(t, fixture_stop(f), 0)
}

@(test)
test_shell_finish_env_moves_only_functions_posix_drops :: proc(t: ^testing.T) {
	env := []string{
		"BASH_FUNC_my-fn%%=() {  echo hi\n}",
		"BASH_FUNC_ok_fn%%=() {  echo ok\n}",
		"BASH_FUNC_a/b%%=() {  echo path\n}",
		"BASH_FUNC_not-fn%%=plain value",
		"BASH_FUNC_%%=() { :; }",
		"PATH=/bin",
	}
	// Only the posix start needs it; other starts and shells keep env as is.
	same := holder.shell_finish_env(.Bash, env, .Init_File)
	testing.expect_value(t, len(same), len(env))
	same = holder.shell_finish_env(.Zsh, env, .Posix_Env)
	testing.expect_value(t, len(same), len(env))

	out := holder.shell_finish_env(.Bash, env, .Posix_Env)
	name, ok_name := _env_last(out, "TERM_BASH_FN_0")
	body, ok_body := _env_last(out, "TERM_BASH_FB_0")
	count, ok_count := _env_last(out, "TERM_BASH_FN_COUNT")
	testing.expect(t, ok_name && name == "my-fn", "invalid-name function moved")
	testing.expect(t, ok_body && body == "() {  echo hi\n}", "its definition moved unchanged")
	testing.expect(t, ok_count && count == "1", "exactly one function moved")
	_, still := _env_last(out, "BASH_FUNC_my-fn%%")
	testing.expect(t, !still, "the original entry is gone, so bash reports no import error")
	// Kept: a valid name (posix imports it), a name with '/' (bash imports it
	// in no mode), a value that is no function, and an empty name.
	for key in ([]string{"BASH_FUNC_ok_fn%%", "BASH_FUNC_a/b%%", "BASH_FUNC_not-fn%%", "BASH_FUNC_%%", "PATH"}) {
		_, kept := _env_last(out, key)
		testing.expectf(t, kept, "%s kept", key)
	}
}

// An exported function whose name is not an identifier works in Term's
// bash and its children, as in a bash started by bash; a command appended
// to its definition never runs.
@(test)
test_bash_imports_function_with_dash_name :: proc(t: ^testing.T) {
	home := fmt.tprintf("/tmp/w35-bash-fn-%d", posix.getpid())
	_ = os.make_directory(home)
	prof := fmt.tprintf("%s/.bash_profile", home)
	pwned := fmt.tprintf("%s/pwned", home)
	_ = os.write_entire_file(prof, "PS1='BPROMPT> '\n")
	defer {
		os.remove(prof)
		os.remove(pwned)
		os.remove(home)
	}

	f := fixture_start()
	c := client_connect(f.path)
	cfg_missing := fmt.tprintf("TERM_CONFIG=%s/no-cfg.json5", home)
	client_spawn(c, 1, {"bash", "-l"}, env = {
		fmt.tprintf("HOME=%s", home), cfg_missing,
		"BASH_FUNC_my-fn%%=() {  echo MYFN_$((40+2))\n}",
		fmt.tprintf("BASH_FUNC_evil-fn%%%%=() {  :\n}; touch %s", pwned),
	})
	testing.expect(t, client_wait_output(c, 1, "BPROMPT>", 3000), "bash showed no prompt")
	_send_text(c, 1, "my-fn; \"$BASH\" -c my-fn; echo DONE_$((1+1))\n")
	testing.expect(t, client_wait_output(c, 1, "DONE_2", 3000), "commands did not finish")
	_send_text(c, 1, "exit\n")
	_ = client_wait_kind(c, proto.MSG_EXITED, 1, 3000)
	out := client_output(c, 1)

	testing.expectf(t, strings.count(out, "MYFN_42") == 2, "my-fn not in shell and child: %q", out)
	testing.expectf(t, !strings.contains(out, "importing function definition for `my-fn'"), "my-fn import error: %q", out)
	testing.expect(t, !os.exists(pwned), "command after a function definition ran")
	client_close(c)
	testing.expect_value(t, fixture_stop(f), 0)
}
