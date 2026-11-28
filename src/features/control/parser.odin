package feature_control

// Term Control Protocol line parser (src/features/control/*). Pure: no I/O.

import "core:strconv"
import "core:strings"

control_parse_request :: proc(line: string) -> (req: Control_Request, err: Control_Parse_Error) {
	s := strings.trim_space(line)
	if len(s) == 0 do return {}, .Empty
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

@(private = "file")
_parse_tab_move :: proc(s: string, pos: ^int) -> (req: Control_Request, err: Control_Parse_Error) {
	req.verb = .Tab_Move
	t_tok, ok_t := _next_token(s, pos)
	if !ok_t do return {}, .Missing_Arg
	req.tab_id = _parse_id(t_tok) or_return
	tok2, ok2 := _next_token(s, pos)
	if !ok2 do return {}, .Missing_Arg
	switch tok2 {
	case "--ungroup":
		req.ungroup = true
	case "--group":
		g_tok, has_g := _next_token(s, pos)
		if !has_g do return {}, .Missing_Arg
		if gid, id_err := _parse_id(g_tok); id_err == .None {
			req.group_id = gid
		} else {
			req.group_name = g_tok
		}
	case:
		idx, is_num := strconv.parse_int(tok2, 10)
		if !is_num || idx < 0 do return {}, .Bad_Arg
		req.index = idx
	}
	if _, extra := _next_token(s, pos); extra do return {}, .Extra_Args
	return req, .None
}

@(private = "file")
_parse_pane_split :: proc(s: string, pos: ^int) -> (req: Control_Request, err: Control_Parse_Error) {
	req.verb = .Pane_Split
	req.ratio = 0.5
	for {
		tok, ok := _next_token(s, pos)
		if !ok do break
		switch tok {
		case "--tab":
			t_tok, has_t := _next_token(s, pos)
			if !has_t do return {}, .Missing_Arg
			req.tab_id = _parse_id(t_tok) or_return
		case "--dir":
			d_tok, has_d := _next_token(s, pos)
			if !has_d do return {}, .Missing_Direction
			switch d_tok {
			case "h", "horizontal", "right": req.split_dir = .Horizontal
			case "v", "vertical", "down":     req.split_dir = .Vertical
			case: return {}, .Bad_Direction
			}
		case "--ratio":
			r_tok, has_r := _next_token(s, pos)
			if !has_r do return {}, .Missing_Arg
			r, r_ok := strconv.parse_f32(r_tok)
			if !r_ok || r <= 0.0 || r >= 1.0 do return {}, .Bad_Arg
			req.ratio = r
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
_parse_pane_close :: proc(s: string, pos: ^int) -> (req: Control_Request, err: Control_Parse_Error) {
	req.verb = .Pane_Close
	if tok, ok := _next_token(s, pos); ok {
		req.pane_id = _parse_id(tok) or_return
		if _, extra := _next_token(s, pos); extra do return {}, .Extra_Args
	}
	return req, .None
}

@(private = "file")
_parse_pane_swap :: proc(s: string, pos: ^int) -> (req: Control_Request, err: Control_Parse_Error) {
	req.verb = .Pane_Swap
	a_tok, ok_a := _next_token(s, pos)
	if !ok_a do return {}, .Missing_Arg
	req.pane_id = _parse_id(a_tok) or_return
	b_tok, ok_b := _next_token(s, pos)
	if !ok_b do return {}, .Missing_Arg
	req.target_pane = _parse_id(b_tok) or_return
	if _, extra := _next_token(s, pos); extra do return {}, .Extra_Args
	return req, .None
}

_next_token :: proc(s: string, pos: ^int) -> (token: string, ok: bool) {
	i := pos^
	for i < len(s) && s[i] == ' ' do i += 1
	if i >= len(s) {
		pos^ = i
		return "", false
	}
	start := i
	for i < len(s) && s[i] != ' ' do i += 1
	pos^ = i
	return s[start:i], true
}

_parse_id :: proc(s: string) -> (id: u32, err: Control_Parse_Error) {
	if len(s) == 0 do return 0, .Bad_Id
	v, ok := strconv.parse_uint(s, 10)
	if !ok || v == 0 || v > 0xFFFF_FFFF do return 0, .Bad_Id
	return u32(v), .None
}
