package feature_session

// The tab's icon: what the program or its process is, in two letters or a
// glyph. A view's choice, not the session's.

import "core:strings"
import extension "../../../packages/vt/extension"
import hl "../../../packages/headless"

// session_resolve_icon returns the short icon glyph for an app status or process name.
session_resolve_icon :: proc(app_status: string, process_name: string) -> string {
	app := strings.to_lower(app_status, context.temp_allocator)
	if strings.contains(app, "claude") || strings.contains(app, "antigravity") || strings.contains(app, "agy") {
		return "✦"
	}
	if strings.contains(app, "cargo") || strings.contains(app, "rust") {
		return "rs"
	}
	if len(app) > 0 && len(app) <= 3 {
		return app
	}

	clean := hl.clean_process_name(process_name)
	p := strings.to_lower(clean, context.temp_allocator)
	if p == "nvim" || p == "vim" || p == "vi" do return "V"
	if p == "git" do return "g"
	if p == "python" || p == "python3" do return "py"
	if p == "node" || p == "bun" || p == "deno" do return "js"
	if p == "go" do return "go"
	if p == "cargo" || p == "rustc" do return "rs"
	if p == "make" || p == "cmake" do return "mk"
	if strings.contains(p, "claude") do return "✦"
	if hl.is_shell_process(p) do return ">"
	if len(p) > 0 {
		return p[:min(2, len(p))]
	}
	return ">"
}

// session_get_tab_icon returns the resolved icon glyph for a session.
session_get_tab_icon :: proc(sess: ^Terminal_Session) -> string {
	if sess == nil do return ">"
	app_id := extension.program_status_app(&sess.program_status)
	scratch_proc: [128]u8
	proc_name := hl.session_foreground_process(sess, scratch_proc[:])
	return session_resolve_icon(app_id, proc_name)
}
