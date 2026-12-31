package feature_control

// Text formatter for Control_Request: the line control_parse_request reads.
// The term CLI and the program kernel build their lines here, never by hand.

import "core:fmt"
import "core:strings"

control_format_request :: proc(req: Control_Request, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	switch req.verb {
	case .Ping:       strings.write_string(&b, "ping")
	case .App_Reload: strings.write_string(&b, "app reload")
	case .View_Ls:
		strings.write_string(&b, "view ls")
		if req.tree do strings.write_string(&b, " --tree")
		if req.json do strings.write_string(&b, " --json")
	case .Group_New:
		strings.write_string(&b, "group new")
		if len(req.name) > 0 { strings.write_string(&b, " --name "); _quoted(&b, req.name) }
		if req.view_id > 0 do fmt.sbprintf(&b, " --view %d", req.view_id)
	case .Group_Ls:
		strings.write_string(&b, "group ls")
		if req.json do strings.write_string(&b, " --json")
	case .Group_Rename, .Group_Close:
		strings.write_string(&b, "group ")
		_quoted(&b, req.group)
		if req.verb == .Group_Close do strings.write_string(&b, " close")
		else { strings.write_string(&b, " rename "); _quoted(&b, req.name) }
	case .Tab_New:
		strings.write_string(&b, "tab new")
		if req.view_id > 0 do fmt.sbprintf(&b, " --view %d", req.view_id)
		if len(req.group) > 0 { strings.write_string(&b, " --group "); _quoted(&b, req.group) }
		if req.session_id > 0 do fmt.sbprintf(&b, " --session %d", req.session_id)
		if len(req.peer) > 0 { strings.write_string(&b, " --peer "); _quoted(&b, req.peer) }
		if req.no_focus do strings.write_string(&b, " --no-focus")
	case .Tab_Close, .Tab_Detach, .Tab_Select, .Tab_Ungroup, .Tab_Rename, .Tab_Move:
		strings.write_string(&b, "tab ")
		_quoted(&b, req.tab)
		_tab_action(&b, req)
	case .Session_Attach, .Session_Focus, .Session_Zoom, .Session_Detach, .Session_Close, .Session_Swap, .Session_Split:
		if req.session_id > 0 do fmt.sbprintf(&b, "session %d", req.session_id)
		else do strings.write_string(&b, "session .")
		if len(req.peer) > 0 { strings.write_string(&b, " --peer "); _quoted(&b, req.peer) }
		_session_action(&b, req)
	case .Popup_New:
		strings.write_string(&b, "popup new")
		if len(req.name) > 0 { strings.write_string(&b, " --title "); _quoted(&b, req.name) }
		if req.session_id > 0 do fmt.sbprintf(&b, " --session %d", req.session_id)
	case .Popup_Ls:
		strings.write_string(&b, "popup ls")
		if req.json do strings.write_string(&b, " --json")
	case .Popup_Close:
		fmt.sbprintf(&b, "popup close %d", req.session_id)
	}
	return strings.to_string(b)
}

@(private = "file")
_tab_action :: proc(b: ^strings.Builder, req: Control_Request) {
	#partial switch req.verb {
	case .Tab_Close:   strings.write_string(b, " close")
	case .Tab_Detach:  strings.write_string(b, " detach")
	case .Tab_Select:  strings.write_string(b, " select")
	case .Tab_Ungroup: strings.write_string(b, " ungroup")
	case .Tab_Rename:
		if req.auto_rename do strings.write_string(b, " rename --auto")
		else { strings.write_string(b, " rename "); _quoted(b, req.name) }
	case .Tab_Move:
		if len(req.group) > 0 { strings.write_string(b, " move --group "); _quoted(b, req.group) }
		else do fmt.sbprintf(b, " move %d", req.index)
	}
}

@(private = "file")
_session_action :: proc(b: ^strings.Builder, req: Control_Request) {
	#partial switch req.verb {
	case .Session_Attach: strings.write_string(b, " attach")
	case .Session_Focus:  strings.write_string(b, " focus")
	case .Session_Zoom:   strings.write_string(b, " zoom")
	case .Session_Detach: strings.write_string(b, " detach")
	case .Session_Close:  strings.write_string(b, " close")
	case .Session_Swap:   fmt.sbprintf(b, " swap %d", req.other_id)
	case .Session_Split:
		strings.write_string(b, " split --dir ")
		strings.write_string(b, "h" if req.split_dir == .Horizontal else "v")
		if req.ratio > 0 do fmt.sbprintf(b, " --ratio %v", req.ratio)
		if req.other_id > 0 do fmt.sbprintf(b, " --session %d", req.other_id)
		if req.no_focus do strings.write_string(b, " --no-focus")
	}
}

// _quoted writes s as one token: as is when it is a plain word, else in
// quotes with \" and \\ (spaces, quotes, a leading '-', empty, or a keyword
// that a ref position reads: new, ls). A control character becomes a space:
// the line is the request's frame.
@(private = "file")
_quoted :: proc(b: ^strings.Builder, s: string) {
	plain := len(s) > 0 && s[0] != '-' && s[0] != '"' && s != "new" && s != "ls"
	for c in transmute([]u8)s do if c == ' ' || c == '"' || c == '\\' || c < 0x20 do plain = false
	if plain {
		strings.write_string(b, s)
		return
	}
	strings.write_byte(b, '"')
	for c in transmute([]u8)s {
		if c < 0x20 { strings.write_byte(b, ' '); continue } // a line is one request: no newline inside
		if c == '"' || c == '\\' do strings.write_byte(b, '\\')
		strings.write_byte(b, c)
	}
	strings.write_byte(b, '"')
}

// control_args_line joins CLI arguments into one protocol line: each is
// written as is, quoted only when the lexer needs it (spaces, quotes,
// backslashes, empty, controls), so `term tab "my tab" rename x` reads as
// the CLI typed it. Unlike control_format_request it leaves keywords and
// options bare: they are the CLI's own words.
control_args_line :: proc(args: []string, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	for a, i in args {
		if i > 0 do strings.write_byte(&b, ' ')
		needs := len(a) == 0 || a[0] == '"'
		for c in transmute([]u8)a do if c == ' ' || c == '"' || c == '\\' || c < 0x20 do needs = true
		if !needs {
			strings.write_string(&b, a)
			continue
		}
		strings.write_byte(&b, '"')
		for c in transmute([]u8)a {
			if c < 0x20 { strings.write_byte(&b, ' '); continue }
			if c == '"' || c == '\\' do strings.write_byte(&b, '\\')
			strings.write_byte(&b, c)
		}
		strings.write_byte(&b, '"')
	}
	return strings.to_string(b)
}
