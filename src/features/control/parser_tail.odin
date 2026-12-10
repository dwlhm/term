package feature_control

// Tail of the pure text-line parser. Kept in its own file so parser.odin stays
// under the project's file-size limit while the as= prefix support lives there.

import "core:strconv"
import decimal "../../../packages/decimal"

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
	v, ok := decimal.parse_u32(s)
	if !ok || v == 0 do return 0, .Bad_Id
	return v, .None
}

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
		idx, is_num := decimal.parse_int(tok2)
		if !is_num || idx < 0 do return {}, .Bad_Arg
		req.index = idx
	}
	if _, extra := _next_token(s, pos); extra do return {}, .Extra_Args
	return req, .None
}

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
			if !r_ok || !(r > 0.0 && r < 1.0) do return {}, .Bad_Arg // NaN fails both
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

_parse_pane_close :: proc(s: string, pos: ^int) -> (req: Control_Request, err: Control_Parse_Error) {
	req.verb = .Pane_Close
	if tok, ok := _next_token(s, pos); ok {
		req.pane_id = _parse_id(tok) or_return
		if _, extra := _next_token(s, pos); extra do return {}, .Extra_Args
	}
	return req, .None
}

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
