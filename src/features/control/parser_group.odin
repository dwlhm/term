package feature_control

// Group request line parsers for Term Control Protocol. Pure: no I/O.

_parse_group_new :: proc(s: string, pos: ^int) -> (req: Control_Request, err: Control_Parse_Error) {
	req.verb = .Group_New
	for {
		tok, ok := _next_token(s, pos)
		if !ok do break
		switch tok {
		case "--name":
			n_tok, has_n := _next_token(s, pos)
			if !has_n do return {}, .Missing_Arg
			req.name = n_tok
		case "--view":
			v_tok, has_v := _next_token(s, pos)
			if !has_v do return {}, .Missing_Arg
			req.view_id = _parse_id(v_tok) or_return
		case: return {}, .Extra_Args
		}
	}
	return req, .None
}

_parse_group_ls :: proc(s: string, pos: ^int) -> (req: Control_Request, err: Control_Parse_Error) {
	req.verb = .Group_Ls
	for {
		tok, ok := _next_token(s, pos)
		if !ok do break
		if tok == "--json" do req.json = true
		else do return {}, .Extra_Args
	}
	return req, .None
}

_parse_group_rename :: proc(s: string, pos: ^int) -> (req: Control_Request, err: Control_Parse_Error) {
	req.verb = .Group_Rename
	g_tok, ok_g := _next_token(s, pos)
	if !ok_g do return {}, .Missing_Arg
	if gid, id_err := _parse_id(g_tok); id_err == .None {
		req.group_id = gid
	} else {
		req.group_name = g_tok
	}
	n_tok, ok_n := _next_token(s, pos)
	if !ok_n do return {}, .Missing_Arg
	req.name = n_tok
	if _, extra := _next_token(s, pos); extra do return {}, .Extra_Args
	return req, .None
}

_parse_group_close :: proc(s: string, pos: ^int) -> (req: Control_Request, err: Control_Parse_Error) {
	req.verb = .Group_Close
	g_tok, ok_g := _next_token(s, pos)
	if !ok_g do return {}, .Missing_Arg
	if gid, id_err := _parse_id(g_tok); id_err == .None {
		req.group_id = gid
	} else {
		req.group_name = g_tok
	}
	if _, extra := _next_token(s, pos); extra do return {}, .Extra_Args
	return req, .None
}
