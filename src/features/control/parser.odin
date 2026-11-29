package feature_control

// Term Control Protocol line parser (src/features/control/*). Pure: no I/O.

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"

import proto "../session_proto"

control_parse_request :: proc(line: string) -> (req: Control_Request, err: Control_Parse_Error) {
	s := strings.trim_space(line)
	if len(s) == 0 do return {}, .Empty
	as, body, perr := _take_as(s)
	if perr != .None do return {}, perr
	req, err = _parse_body(body)
	if err != .None do return {}, err
	req.as = as
	return req, .None
}

control_principal_problem :: proc(name: string) -> string {
	if len(name) == 0 do return "a principal cannot be empty"
	if len(name) > proto.NARROW_PRINCIPAL_MAX do return fmt.tprintf("a principal is at most %d bytes", proto.NARROW_PRINCIPAL_MAX)
	if name == "local" do return "the name \"local\" belongs to the local transport"
	if !utf8.valid_string(name) do return "a principal is UTF-8 text"
	for r in name {
		if r < 0x20 || r == 0x7f || (r >= 0x80 && r < 0xa0) do return "a principal has no control characters"
		if r == '/' || r == '\\' do return "a principal cannot contain a path separator"
	}
	if name == "." || name == ".." do return "a principal cannot be a directory entry"
	return ""
}

@(private = "file")
_take_as :: proc(s: string) -> (as: string, body: string, err: Control_Parse_Error) {
	if !strings.has_prefix(s, "as=") do return "", s, .None
	rest := s[3:]
	end := strings.index_byte(rest, ' ')
	if end < 0 do return "", "", .Missing_Arg
	as = rest[:end]
	if control_principal_problem(as) != "" do return "", "", .Bad_Principal
	body = strings.trim_space(rest[end + 1:])
	if len(body) == 0 do return "", "", .Empty
	return as, body, .None
}

@(private = "file")
_parse_body :: proc(s: string) -> (req: Control_Request, err: Control_Parse_Error) {
	pos := 0
	v0, _ := _next_token(s, &pos)
	if v0 == "ping" {
		if _, extra := _next_token(s, &pos); extra do return {}, .Extra_Args
		return {verb = .Ping}, .None
	}
	v1, has_v1 := _next_token(s, &pos)
	if !has_v1 do return {}, .Unknown_Verb
	switch v0 {
	case "view":
		if v1 != "ls" do return {}, .Unknown_Verb
		return _parse_view_ls(s, &pos)
	case "group":
		switch v1 {
		case "new":    return _parse_group_new(s, &pos)
		case "ls":     return _parse_group_ls(s, &pos)
		case "rename": return _parse_group_rename(s, &pos)
		case "close":  return _parse_group_close(s, &pos)
		case: return {}, .Unknown_Verb
		}
	case "tab":
		switch v1 {
		case "new":    return _parse_tab_new(s, &pos)
		case "close":  return _parse_tab_close(s, &pos)
		case "rename": return _parse_tab_rename(s, &pos)
		case "move":   return _parse_tab_move(s, &pos)
		case: return {}, .Unknown_Verb
		}
	case "pane":
		switch v1 {
		case "split": return _parse_pane_split(s, &pos)
		case "close": return _parse_pane_close(s, &pos)
		case "swap":  return _parse_pane_swap(s, &pos)
		case: return {}, .Unknown_Verb
		}
	}
	return {}, .Unknown_Verb
}

@(private = "file")
_parse_view_ls :: proc(s: string, pos: ^int) -> (req: Control_Request, err: Control_Parse_Error) {
	req.verb = .View_Ls
	for {
		tok, ok := _next_token(s, pos)
		if !ok do break
		if tok == "--tree" do req.tree = true
		else do return {}, .Extra_Args
	}
	return req, .None
}

@(private = "file")
_parse_tab_new :: proc(s: string, pos: ^int) -> (req: Control_Request, err: Control_Parse_Error) {
	req.verb = .Tab_New
	for {
		tok, ok := _next_token(s, pos)
		if !ok do break
		switch tok {
		case "--view":
			v_tok, has_v := _next_token(s, pos)
			if !has_v do return {}, .Missing_Arg
			req.view_id = _parse_id(v_tok) or_return
		case "--group":
			g_tok, has_g := _next_token(s, pos)
			if !has_g do return {}, .Missing_Arg
			if gid, id_err := _parse_id(g_tok); id_err == .None {
				req.group_id = gid
			} else {
				req.group_name = g_tok
			}
		case "--session":
			s_tok, has_s := _next_token(s, pos)
			if !has_s do return {}, .Missing_Arg
			req.session_id = _parse_id(s_tok) or_return
		case: return {}, .Extra_Args
		}
	}
	return req, .None
}

@(private = "file")
_parse_tab_close :: proc(s: string, pos: ^int) -> (req: Control_Request, err: Control_Parse_Error) {
	req.verb = .Tab_Close
	if tok, ok := _next_token(s, pos); ok {
		req.tab_id = _parse_id(tok) or_return
		if _, extra := _next_token(s, pos); extra do return {}, .Extra_Args
	}
	return req, .None
}

@(private = "file")
_parse_tab_rename :: proc(s: string, pos: ^int) -> (req: Control_Request, err: Control_Parse_Error) {
	req.verb = .Tab_Rename
	tok1, ok1 := _next_token(s, pos)
	if !ok1 do return {}, .Missing_Arg
	tok2, ok2 := _next_token(s, pos)
	if ok2 {
		req.tab_id = _parse_id(tok1) or_return
		if tok2 == "--auto" do req.auto_rename = true
		else do req.name = tok2
		if _, extra := _next_token(s, pos); extra do return {}, .Extra_Args
		return req, .None
	}
	if tok1 == "--auto" do req.auto_rename = true
	else do req.name = tok1
	return req, .None
}
