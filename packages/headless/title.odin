package headless

import "core:strings"
import terminal "../vt"

// is_shell_process returns true if the process name represents a standard interactive shell.
is_shell_process :: proc(proc_name: string) -> bool {
	switch proc_name {
	case "zsh", "bash", "sh", "fish", "csh", "tcsh", "dash", "ksh":
		return true
	case "-zsh", "-bash", "-sh", "-fish", "-csh", "-tcsh", "-dash", "-ksh":
		return true
	}
	return false
}

// clean_process_name strips Nix and wrapper prefixes/suffixes (.name-wrapped -> name).
clean_process_name :: proc(name: string) -> string {
	s := strings.trim_space(name)
	if strings.has_prefix(s, ".") && strings.has_suffix(s, "-wrapped") {
		return s[1:len(s)-len("-wrapped")]
	}
	if strings.has_suffix(s, "-wrapped") {
		return s[:len(s)-len("-wrapped")]
	}
	if strings.has_prefix(s, ".") && len(s) > 1 {
		return s[1:]
	}
	return s
}

// is_wrapper_process checks if a process name is a wrapper binary.
is_wrapper_process :: proc(proc_name: string) -> bool {
	if strings.has_prefix(proc_name, ".") && strings.has_suffix(proc_name, "-wrapped") do return true
	if strings.has_suffix(proc_name, "-wrapped") do return true
	return false
}

// session_folder_name extracts the short folder name from a working directory path.
folder_name :: proc(cwd, home: string) -> string {
	s := strings.trim_right_space(cwd)
	for len(s) > 1 && s[len(s)-1] == '/' {
		s = s[:len(s)-1]
	}
	if len(s) == 0 do return ""
	if s == "/" || s == "~" do return s
	if len(home) > 0 && s == home do return "~"
	if idx := strings.last_index_byte(s, '/'); idx >= 0 {
		return s[idx+1:]
	}
	return s
}

// Tab_Title_Inputs holds pure inputs to determine a tab's title according to SS-8 T4.
Tab_Title_Inputs :: struct {
	home:          string, // $HOME: its cwd shows as "~"
	custom_title:  string,
	program_title: string,
	running_cmd:   string,
	is_running:    bool,
	cwd:           string,
	fallback:      string,
}

// select_tab_title is the pure title selector (T4 hierarchy):
// 1. Rename user menempel
// 2. Judul program (OSC 0/2) bila ada
// 3. Saat perintah jalan = perintah yang diketik (TIDAK PERNAH nama biner wrapper)
// 4. Di prompt = nama folder
// 5. Fallback default
select_tab_title :: proc(inputs: Tab_Title_Inputs) -> string {
	if len(inputs.custom_title) > 0 {
		return inputs.custom_title
	}
	if len(inputs.program_title) > 0 {
		return inputs.program_title
	}
	if inputs.is_running && len(inputs.running_cmd) > 0 {
		clean := clean_process_name(inputs.running_cmd)
		if !is_wrapper_process(clean) && len(clean) > 0 {
			return clean
		}
	}
	folder := folder_name(inputs.cwd, inputs.home)
	if len(folder) > 0 {
		return folder
	}
	if len(inputs.fallback) > 0 {
		return inputs.fallback
	}
	return DEFAULT_TITLE
}

// session_foreground_process returns the foreground process name the link owner last reported.
session_foreground_process :: proc(sess: ^Session, out_buf: []u8) -> string {
	name := session_process_name(sess)
	return string(out_buf[:copy(out_buf, name)])
}

// session_current_cwd returns the working directory (preferring OSC 7, falling back to PTY OS query).
session_current_cwd :: proc(sess: ^Session, out_buf: []u8) -> string {
	if sess == nil do return ""

	// 1. OSC 7 path if reported by shell
	osc7_path := model_cwd_path(sess)
	if len(osc7_path) > 0 {
		copy_len := min(len(osc7_path), len(out_buf))
		copy(out_buf[:copy_len], osc7_path[:copy_len])
		return string(out_buf[:copy_len])
	}

	// 2. The foreground process cwd the link owner last reported
	return string(out_buf[:copy(out_buf, session_process_cwd(sess))])
}

// session_resolve_title determines the effective title using select_tab_title.
session_resolve_title :: proc(sess: ^Session, out_buf: []u8, home: string, default_fallback: string = DEFAULT_TITLE) -> string {
	if sess == nil || len(out_buf) == 0 do return default_fallback

	osc_title := terminal.terminal_title(&sess.term)

	scratch_proc: [128]u8
	proc_name := session_foreground_process(sess, scratch_proc[:])
	cmd := session_command(sess)
	running_cmd := cmd if len(cmd) > 0 else proc_name
	is_running := session_is_running_job(sess)

	scratch_cwd: [1024]u8
	cwd := session_current_cwd(sess, scratch_cwd[:])

	res := select_tab_title(Tab_Title_Inputs{
		program_title = osc_title,
		running_cmd   = running_cmd,
		is_running    = is_running,
		cwd           = cwd,
		home          = home,
		fallback      = default_fallback,
	})

	copy_len := min(len(res), len(out_buf))
	copy(out_buf[:copy_len], res[:copy_len])
	return string(out_buf[:copy_len])
}

// DEFAULT_TITLE: a session's title when nothing names it.
DEFAULT_TITLE :: "Shell"
