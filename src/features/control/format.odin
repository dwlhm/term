package feature_control

// Text formatter for Control_Request. The optional as= prefix is emitted here
// so a request that crosses the app path round-trips through the parser.

import "core:fmt"
import "core:strings"

control_format_request :: proc(req: Control_Request, buf: []u8) -> string {
	body := _control_format_body(req, buf)
	if len(req.as) == 0 do return body
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "as=%s %s", req.as, body)
	s := strings.to_string(b)
	copy(buf, s)
	return string(buf[:len(s)])
}

@(private = "file")
_control_format_body :: proc(req: Control_Request, buf: []u8) -> string {
	#partial switch req.verb {
	case .Ping: return fmt.bprintf(buf, "ping")
	case .View_Ls:
		if req.tree do return fmt.bprintf(buf, "view ls --tree")
		return fmt.bprintf(buf, "view ls")
	case .Group_New:    return _fmt_group_new(req, buf)
	case .Group_Ls:
		if req.json do return fmt.bprintf(buf, "group ls --json")
		return fmt.bprintf(buf, "group ls")
	case .Group_Rename: return _fmt_group_rename(req, buf)
	case .Group_Close:  return _fmt_group_close(req, buf)
	case .Tab_New:      return _fmt_tab_new(req, buf)
	case .Tab_Close:
		if req.tab_id > 0 do return fmt.bprintf(buf, "tab close %d", req.tab_id)
		return fmt.bprintf(buf, "tab close")
	case .Tab_Rename:   return _fmt_tab_rename(req, buf)
	case .Tab_Move:
		if req.ungroup do return fmt.bprintf(buf, "tab move %d --ungroup", req.tab_id)
		if req.group_id > 0 do return fmt.bprintf(buf, "tab move %d --group %d", req.tab_id, req.group_id)
		if len(req.group_name) > 0 do return fmt.bprintf(buf, "tab move %d --group %s", req.tab_id, req.group_name)
		return fmt.bprintf(buf, "tab move %d %d", req.tab_id, req.index)
	case .Pane_Split:   return _fmt_pane_split(req, buf)
	case .Pane_Close:
		if req.pane_id > 0 do return fmt.bprintf(buf, "pane close %d", req.pane_id)
		return fmt.bprintf(buf, "pane close")
	case .Pane_Swap:    return fmt.bprintf(buf, "pane swap %d %d", req.pane_id, req.target_pane)
	}
	return ""
}

@(private = "file")
_fmt_group_new :: proc(req: Control_Request, buf: []u8) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "group new")
	if len(req.name) > 0 do fmt.sbprintf(&b, " --name %s", req.name)
	if req.view_id > 0 do fmt.sbprintf(&b, " --view %d", req.view_id)
	s := strings.to_string(b)
	copy(buf, s)
	return string(buf[:len(s)])
}

@(private = "file")
_fmt_group_rename :: proc(req: Control_Request, buf: []u8) -> string {
	target := req.group_name if len(req.group_name) > 0 else fmt.tprintf("%d", req.group_id)
	return fmt.bprintf(buf, "group rename %s %s", target, req.name)
}

@(private = "file")
_fmt_group_close :: proc(req: Control_Request, buf: []u8) -> string {
	target := req.group_name if len(req.group_name) > 0 else fmt.tprintf("%d", req.group_id)
	return fmt.bprintf(buf, "group close %s", target)
}

@(private = "file")
_fmt_tab_new :: proc(req: Control_Request, buf: []u8) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "tab new")
	if req.view_id > 0 do fmt.sbprintf(&b, " --view %d", req.view_id)
	if req.group_id > 0 do fmt.sbprintf(&b, " --group %d", req.group_id)
	else if len(req.group_name) > 0 do fmt.sbprintf(&b, " --group %s", req.group_name)
	if req.session_id > 0 do fmt.sbprintf(&b, " --session %d", req.session_id)
	s := strings.to_string(b)
	copy(buf, s)
	return string(buf[:len(s)])
}

@(private = "file")
_fmt_tab_rename :: proc(req: Control_Request, buf: []u8) -> string {
	if req.tab_id > 0 {
		if req.auto_rename do return fmt.bprintf(buf, "tab rename %d --auto", req.tab_id)
		return fmt.bprintf(buf, "tab rename %d %s", req.tab_id, req.name)
	}
	if req.auto_rename do return fmt.bprintf(buf, "tab rename --auto")
	return fmt.bprintf(buf, "tab rename %s", req.name)
}

@(private = "file")
_fmt_pane_split :: proc(req: Control_Request, buf: []u8) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "pane split")
	if req.tab_id > 0 do fmt.sbprintf(&b, " --tab %d", req.tab_id)
	dir := "h" if req.split_dir == .Horizontal else "v"
	fmt.sbprintf(&b, " --dir %s", dir)
	if req.ratio > 0.0 && req.ratio != 0.5 do fmt.sbprintf(&b, " --ratio %.2f", req.ratio)
	if req.session_id > 0 do fmt.sbprintf(&b, " --session %d", req.session_id)
	s := strings.to_string(b)
	copy(buf, s)
	return string(buf[:len(s)])
}
