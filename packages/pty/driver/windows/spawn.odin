#+build windows
package pty_windows

// Windows ConPTY process spawn: env validation, PATH resolution, Windows
// command-line quoting, UTF-16 sorted environment block, ConPTY + Job Object
// creation, and CREATE_SUSPENDED assignment.

import "base:runtime"
import "core:slice"
import "core:strings"
import windows "core:sys/windows"
import "core:unicode/utf16"
import pty "../.."

@(private = "file")
_DEFAULT_SHELL :: `C:\Windows\System32\cmd.exe`

@(private = "file")
_to_utf16_z :: proc(s: string, allocator := context.temp_allocator) -> []u16 {
	buf := make([]u16, len(s) * 2 + 2, allocator)
	n := utf16.encode_string(buf[:len(buf) - 1], s)
	buf[n] = 0
	return buf[:n + 1]
}

@(private = "file")
_env_value_ci :: proc(env: []string, key: string) -> string {
	#reverse for entry in env {
		eq := strings.index_byte(entry, '=')
		if eq == len(key) && strings.equal_fold(entry[:eq], key) {
			return entry[eq + 1:]
		}
	}
	return ""
}

@(private = "file")
_is_regular_file_win :: proc(path: string) -> bool {
	if len(path) == 0 do return false
	w := _to_utf16_z(path, context.temp_allocator)
	attr := windows.GetFileAttributesW(cstring16(&w[0]))
	if attr == windows.INVALID_FILE_ATTRIBUTES do return false
	return (attr & windows.FILE_ATTRIBUTE_DIRECTORY) == 0
}

@(private = "file")
_has_path_sep :: proc(s: string) -> bool {
	return strings.index_byte(s, '\\') >= 0 || strings.index_byte(s, '/') >= 0 || strings.index_byte(s, ':') >= 0
}

@(private = "file")
_has_extension :: proc(s: string) -> bool {
	last_sep := max(strings.last_index_byte(s, '\\'), strings.last_index_byte(s, '/'))
	base := s[last_sep + 1:] if last_sep >= 0 else s
	dot := strings.last_index_byte(base, '.')
	return dot > 0 && dot < len(base) - 1
}

@(private = "file")
_try_with_exts :: proc(base: string) -> (string, bool) {
	if _is_regular_file_win(base) do return base, true
	if !_has_extension(base) {
		for ext in ([]string{".exe", ".com"}) {
			cand := strings.concatenate({base, ext}, context.temp_allocator)
			if _is_regular_file_win(cand) do return cand, true
		}
	}
	return "", false
}

@(private = "file")
_resolve_program :: proc(prog: string, env: []string, cwd: string) -> (string, bool) {
	if len(prog) == 0 do return "", false
	if _has_path_sep(prog) {
		full := prog
		if len(cwd) > 0 && !(len(prog) >= 2 && prog[1] == ':') && prog[0] != '\\' && prog[0] != '/' {
			full = strings.concatenate({cwd, `\`, prog}, context.temp_allocator)
		}
		return _try_with_exts(full)
	}

	search := _env_value_ci(env, "PATH")
	if len(search) == 0 do search = `C:\Windows\System32;C:\Windows`
	for dir in strings.split_iterator(&search, ";") {
		d := strings.trim_space(dir)
		if len(d) == 0 do continue
		sep := "" if (d[len(d) - 1] == '\\' || d[len(d) - 1] == '/') else `\`
		cand := strings.concatenate({d, sep, prog}, context.temp_allocator)
		if resolved, ok := _try_with_exts(cand); ok do return resolved, true
	}
	return "", false
}

// _append_quoted_arg quotes one argument using standard Windows CommandLineToArgvW rules.
@(private = "file")
_append_quoted_arg :: proc(b: ^strings.Builder, arg: string) {
	needs_quote := len(arg) == 0
	for i in 0 ..< len(arg) {
		if arg[i] == ' ' || arg[i] == '\t' || arg[i] == '"' {
			needs_quote = true
			break
		}
	}
	if !needs_quote {
		strings.write_string(b, arg)
		return
	}
	strings.write_byte(b, '"')
	bs := 0
	for i in 0 ..< len(arg) {
		c := arg[i]
		if c == '\\' {
			bs += 1
		} else if c == '"' {
			for _ in 0 ..< bs * 2 + 1 do strings.write_byte(b, '\\')
			strings.write_byte(b, '"')
			bs = 0
		} else {
			for _ in 0 ..< bs do strings.write_byte(b, '\\')
			bs = 0
			strings.write_byte(b, c)
		}
	}
	for _ in 0 ..< bs * 2 do strings.write_byte(b, '\\')
	strings.write_byte(b, '"')
}

@(private = "file")
_build_cmdline_utf16 :: proc(exe: string, argv: []string, allocator := context.temp_allocator) -> []u16 {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	_append_quoted_arg(&b, exe)
	for arg in argv {
		strings.write_byte(&b, ' ')
		_append_quoted_arg(&b, arg)
	}
	return _to_utf16_z(strings.to_string(b), allocator)
}

// _build_env_block constructs a case-insensitively sorted, double-NUL-terminated
// UTF-16 environment block for CreateProcessW(CREATE_UNICODE_ENVIRONMENT).
@(private = "file")
_build_env_block :: proc(env: []string, allocator := context.temp_allocator) -> []u16 {
	if len(env) == 0 {
		out := make([]u16, 2, allocator)
		return out
	}
	sorted := make([]string, len(env), allocator)
	copy(sorted, env)
	slice.sort_by(sorted, proc(a, b: string) -> bool {
		ka := a[:strings.index_byte(a, '=')]
		kb := b[:strings.index_byte(b, '=')]
		n := min(len(ka), len(kb))
		for i in 0 ..< n {
			// Windows compares env keys case-insensitively by uppercasing (letters < '_' = 95).
			ca := ka[i] - 32 if (ka[i] >= 'a' && ka[i] <= 'z') else ka[i]
			cb := kb[i] - 32 if (kb[i] >= 'a' && kb[i] <= 'z') else kb[i]
			if ca != cb do return ca < cb
		}
		return len(ka) < len(kb)
	})

	out := make([dynamic]u16, 0, 256, allocator)
	for entry in sorted {
		w := _to_utf16_z(entry, allocator)
		append(&out, ..w)
	}
	append(&out, 0)
	return out[:]
}

@(private = "package")
_spawn :: proc(cfg: pty.Pty_Config) -> (master: pty.Pty, child: pty.Child, err: pty.Pty_Error) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	for entry in cfg.env {
		if strings.index_byte(entry, '=') <= 0 do return {}, {}, .Invalid_Env
	}

	prog := cfg.shell
	if len(prog) == 0 {
		prog = _env_value_ci(cfg.env, "COMSPEC")
		if len(prog) == 0 do prog = _DEFAULT_SHELL
	}
	exe, exe_ok := _resolve_program(prog, cfg.env, cfg.cwd)
	if !exe_ok do return {}, {}, .Exec_Failed

	// Create unidirectional overlapped-Term / synchronous-ConPTY pipe pairs.
	out_term, out_conpty, ok_out := _make_conpty_pipe(inbound = true)
	if !ok_out do return {}, {}, .Master_Open_Failed
	in_term, in_conpty, ok_in := _make_conpty_pipe(inbound = false)
	if !ok_in {
		windows.CloseHandle(out_term)
		windows.CloseHandle(out_conpty)
		return {}, {}, .Master_Open_Failed
	}

	cols := windows.SHORT(clamp(cfg.cols, 1, int(max(windows.SHORT))))
	rows := windows.SHORT(clamp(cfg.rows, 1, int(max(windows.SHORT))))
	hpc: HPCON
	hr := CreatePseudoConsole(windows.COORD{X = cols, Y = rows}, in_conpty, out_conpty, 0, &hpc)
	// Always close host copies of ConPTY's ends right after CreatePseudoConsole.
	windows.CloseHandle(in_conpty)
	windows.CloseHandle(out_conpty)
	if hr < 0 || hpc == nil {
		windows.CloseHandle(out_term)
		windows.CloseHandle(in_term)
		return {}, {}, .Master_Open_Failed
	}

	rev := windows.CreateEventW(nil, true, false, nil)
	wev := windows.CreateEventW(nil, true, false, nil)
	if rev == nil || wev == nil {
		if rev != nil do windows.CloseHandle(rev)
		if wev != nil do windows.CloseHandle(wev)
		windows.CloseHandle(out_term)
		windows.CloseHandle(in_term)
		ClosePseudoConsole(hpc)
		return {}, {}, .Master_Open_Failed
	}

	// Create Job Object with KILL_ON_JOB_CLOSE so hangup kills the entire tree.
	job := CreateJobObjectW(nil, nil)
	if job == nil {
		windows.CloseHandle(rev)
		windows.CloseHandle(wev)
		windows.CloseHandle(out_term)
		windows.CloseHandle(in_term)
		ClosePseudoConsole(hpc)
		return {}, {}, .Fork_Failed
	}
	limits: JOBOBJECT_EXTENDED_LIMIT_INFORMATION
	limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
	if !SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits, size_of(limits)) {
		windows.CloseHandle(job)
		windows.CloseHandle(rev)
		windows.CloseHandle(wev)
		windows.CloseHandle(out_term)
		windows.CloseHandle(in_term)
		ClosePseudoConsole(hpc)
		return {}, {}, .Fork_Failed
	}

	release_fn := _release_pseudo_console()
	job_iocp: windows.HANDLE
	job_watch: windows.HANDLE
	if release_fn == nil {
		// Pre-26100: associate IOCP + duplicate job handle for active-process-zero detection.
		job_iocp = windows.CreateIoCompletionPort(windows.INVALID_HANDLE_VALUE, nil, 0, 1)
		cur := windows.GetCurrentProcess()
		dup_ok := job_iocp != nil && bool(windows.DuplicateHandle(cur, job, cur, &job_watch, 0, false, windows.DUPLICATE_SAME_ACCESS))
		if dup_ok {
			acp := JOBOBJECT_ASSOCIATE_COMPLETION_PORT{
				CompletionKey  = windows.PVOID(uintptr(_IOCP_KEY_JOB)),
				CompletionPort = job_iocp,
			}
			if !SetInformationJobObject(job, JobObjectAssociateCompletionPortInformation, &acp, size_of(acp)) {
				dup_ok = false
			}
		}
		if !dup_ok {
			if job_watch != nil do windows.CloseHandle(job_watch)
			if job_iocp != nil do windows.CloseHandle(job_iocp)
			windows.CloseHandle(job)
			windows.CloseHandle(rev)
			windows.CloseHandle(wev)
			windows.CloseHandle(out_term)
			windows.CloseHandle(in_term)
			ClosePseudoConsole(hpc)
			return {}, {}, .Fork_Failed
		}
	}

	// Build STARTUPINFOEXW with PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE.
	attr_size: windows.SIZE_T
	_ = InitializeProcThreadAttributeList(nil, 1, 0, &attr_size)
	attr_words := make([]uintptr, max(1, (int(attr_size) + size_of(uintptr) - 1) / size_of(uintptr)))
	defer delete(attr_words)
	attr_list := PROC_THREAD_ATTRIBUTE_LIST(raw_data(attr_words))
	if !InitializeProcThreadAttributeList(attr_list, 1, 0, &attr_size) {
		if job_watch != nil do windows.CloseHandle(job_watch)
		if job_iocp != nil do windows.CloseHandle(job_iocp)
		windows.CloseHandle(job)
		windows.CloseHandle(rev)
		windows.CloseHandle(wev)
		windows.CloseHandle(out_term)
		windows.CloseHandle(in_term)
		ClosePseudoConsole(hpc)
		return {}, {}, .Fork_Failed
	}
	defer DeleteProcThreadAttributeList(attr_list)

	if !UpdateProcThreadAttribute(
		attr_list,
		0,
		PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE,
		windows.PVOID(hpc),
		size_of(HPCON),
		nil,
		nil,
	) {
		if job_watch != nil do windows.CloseHandle(job_watch)
		if job_iocp != nil do windows.CloseHandle(job_iocp)
		windows.CloseHandle(job)
		windows.CloseHandle(rev)
		windows.CloseHandle(wev)
		windows.CloseHandle(out_term)
		windows.CloseHandle(in_term)
		ClosePseudoConsole(hpc)
		return {}, {}, .Fork_Failed
	}

	si: STARTUPINFOEXW
	si.StartupInfo.cb = size_of(STARTUPINFOEXW)
	// Required when parent's stdio is redirected (e.g. CI runners): setting
	// STARTF_USESTDHANDLES with nil hStd* prevents CreateProcessW from copying
	// the parent's redirected pipes so ConPTY wires stdin/stdout/stderr itself
	// (Microsoft Terminal ConptyConnection.cpp).
	si.StartupInfo.dwFlags = windows.STARTF_USESTDHANDLES
	si.lpAttributeList = attr_list

	wexe := _to_utf16_z(exe, context.temp_allocator)
	wcmd := _build_cmdline_utf16(exe, cfg.argv, context.temp_allocator)
	wenv := _build_env_block(cfg.env, context.temp_allocator)
	var_cwd: windows.LPCWSTR
	if len(cfg.cwd) > 0 {
		wcwd := _to_utf16_z(cfg.cwd, context.temp_allocator)
		var_cwd = cstring16(&wcwd[0])
	}

	pi: windows.PROCESS_INFORMATION
	flags := windows.DWORD(windows.EXTENDED_STARTUPINFO_PRESENT | windows.CREATE_UNICODE_ENVIRONMENT | windows.CREATE_SUSPENDED)
	if !windows.CreateProcessW(
		cstring16(&wexe[0]),
		cstring16(&wcmd[0]),
		nil,
		nil,
		false,
		flags,
		raw_data(wenv),
		var_cwd,
		&si.StartupInfo,
		&pi,
	) {
		if job_watch != nil do windows.CloseHandle(job_watch)
		if job_iocp != nil do windows.CloseHandle(job_iocp)
		windows.CloseHandle(job)
		windows.CloseHandle(rev)
		windows.CloseHandle(wev)
		windows.CloseHandle(out_term)
		windows.CloseHandle(in_term)
		ClosePseudoConsole(hpc)
		return {}, {}, .Exec_Failed
	}

	if !AssignProcessToJobObject(job, pi.hProcess) {
		_ = windows.TerminateProcess(pi.hProcess, 1)
		windows.CloseHandle(pi.hThread)
		windows.CloseHandle(pi.hProcess)
		if job_watch != nil do windows.CloseHandle(job_watch)
		if job_iocp != nil do windows.CloseHandle(job_iocp)
		windows.CloseHandle(job)
		windows.CloseHandle(rev)
		windows.CloseHandle(wev)
		windows.CloseHandle(out_term)
		windows.CloseHandle(in_term)
		ClosePseudoConsole(hpc)
		return {}, {}, .Fork_Failed
	}

	_ = windows.ResumeThread(pi.hThread)
	windows.CloseHandle(pi.hThread)

	owners := u32(1) if release_fn != nil else u32(2)
	closer := _closer_alloc(hpc, job_iocp, job_watch, owners)
	if closer == nil {
		_ = TerminateJobObject(job, 1)
		windows.CloseHandle(pi.hProcess)
		windows.CloseHandle(job)
		windows.CloseHandle(rev)
		windows.CloseHandle(wev)
		windows.CloseHandle(out_term)
		windows.CloseHandle(in_term)
		ClosePseudoConsole(hpc)
		if job_iocp != nil do windows.CloseHandle(job_iocp)
		if job_watch != nil do windows.CloseHandle(job_watch)
		return {}, {}, .Fork_Failed
	}

	wp := new(_Win_Pty)
	wp.allocator = context.allocator
	wp.closer = closer
	wp.out_pipe = out_term
	wp.in_pipe = in_term
	wp.read_ev = rev
	wp.write_ev = wev

	if release_fn != nil {
		if release_fn(hpc) >= 0 {
			wp.released = true
		}
	} else {
		wp.close_thread = windows.CreateThread(nil, 0, _conpty_watch_thread, closer, 0, nil)
		if wp.close_thread == nil {
			_ = TerminateJobObject(job, 1)
			windows.CloseHandle(pi.hProcess)
			windows.CloseHandle(job)
			windows.CloseHandle(rev)
			windows.CloseHandle(wev)
			windows.CloseHandle(out_term)
			windows.CloseHandle(in_term)
			_close_hpc_once(closer)
			_closer_release(closer) // drop thread's ref
			_closer_release(closer) // drop master's ref
			free(wp, wp.allocator)
			return {}, {}, .Fork_Failed
		}
	}

	wc := new(_Win_Child)
	wc.allocator = context.allocator
	wc.hProcess = pi.hProcess
	wc.hJob = job
	wc.pid = u32(pi.dwProcessId)

	if !_pty_and_child_register(wp, wc) {
		_ = TerminateJobObject(job, 1)
		windows.CloseHandle(out_term)
		windows.CloseHandle(in_term)
		if wp.close_thread != nil {
			if closer.job_iocp != nil do _ = windows.PostQueuedCompletionStatus(closer.job_iocp, 0, _IOCP_KEY_SHUTDOWN, nil)
			_ = windows.WaitForSingleObject(wp.close_thread, 50)
			windows.CloseHandle(wp.close_thread)
			_closer_release(closer)
		} else {
			_close_hpc_once(closer)
			_closer_release(closer)
		}
		windows.CloseHandle(rev)
		windows.CloseHandle(wev)
		windows.CloseHandle(pi.hProcess)
		windows.CloseHandle(job)
		free(wp, wp.allocator)
		free(wc, wc.allocator)
		return {}, {}, .Fork_Failed
	}

	return {_raw = uintptr(wp)}, {_raw = uintptr(wc), pid = wc.pid}, .None
}
