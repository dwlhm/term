package feature_control

// Term Control Protocol line parser (src/features/control/*). Pure: no I/O.
// The grammar follows the term CLI: thing, target, action.
//
//   ping · app reload · view ls [--tree] [--json] · group ls [--json]
//   group new [--name <q>]          group <ref> rename <q> | close
//   tab new [--view <id>] [--group <ref>] [--session <id>] [--peer <name>] [--no-focus]
//   tab <ref> close | detach | select | rename <q> | rename --auto
//           | move --group <ref> | move <n> | ungroup
//   session <id|.> [--peer <name>] attach | focus | zoom | detach | close | swap <id>
//           | split [--dir h|v] [--ratio r] [--session <id>] [--no-focus]
//   popup new [--title <q>] [--session <id>]     popup ls [--json]
//   popup close <id>
//
// --peer names the linked machine the request's sessions live on; tabs and
// groups are always this window's.
// A ref is an id, a title or name, or "."; a <q> or ref with spaces, quotes
// or a leading '-', or one that reads as a keyword (new, ls), is written
// quoted (control_format_request does it).

import "core:strconv"
import "core:strings"
import decimal "../../../packages/decimal"

control_parse_request :: proc(line: string) -> (req: Control_Request, err: Control_Parse_Error) {
	p := _Lexer{s = strings.trim_space(line)}
	if len(p.s) == 0 do return {}, .Empty
	head, quoted := _take(&p) or_return
	if quoted do return {}, .Unknown_Verb
	switch head {
	case "ping":    req.verb = .Ping
	case "app":     _app(&p, &req) or_return
	case "view":    _view(&p, &req) or_return
	case "group":   _group(&p, &req) or_return
	case "tab":     _tab(&p, &req) or_return
	case "session": _session(&p, &req) or_return
	case "popup":   _popup(&p, &req) or_return
	case:           return {}, .Unknown_Verb
	}
	if _, more := _peek(&p); more do return {}, .Extra_Args
	return req, .None
}

@(private = "file")
_app :: proc(p: ^_Lexer, req: ^Control_Request) -> Control_Parse_Error {
	if (_keyword(p) or_return) != "reload" do return .Unknown_Verb
	req.verb = .App_Reload
	return .None
}

@(private = "file")
_view :: proc(p: ^_Lexer, req: ^Control_Request) -> Control_Parse_Error {
	if (_keyword(p) or_return) != "ls" do return .Unknown_Verb
	req.verb = .View_Ls
	for _flag_next(p) {
		switch _keyword(p) or_return {
		case "--tree": req.tree = true
		case "--json": req.json = true
		case:          return .Extra_Args
		}
	}
	return .None
}

@(private = "file")
_group :: proc(p: ^_Lexer, req: ^Control_Request) -> Control_Parse_Error {
	ref, quoted := _take(p) or_return
	if !quoted && ref == "new" {
		req.verb = .Group_New
		for _flag_next(p) {
			switch _keyword(p) or_return {
			case "--name": req.name = _name(p) or_return
			case "--view": req.view_id = _parse_id(_arg(p) or_return) or_return
			case:          return .Extra_Args
			}
		}
		return .None
	}
	if !quoted && ref == "ls" {
		req.verb = .Group_Ls
		for _flag_next(p) {
			if (_keyword(p) or_return) != "--json" do return .Extra_Args
			req.json = true
		}
		return .None
	}
	req.group = ref
	switch _keyword(p) or_return {
	case "rename":
		req.verb = .Group_Rename
		req.name = _name(p) or_return
	case "close":
		req.verb = .Group_Close
	case:
		return .Unknown_Verb
	}
	return .None
}

@(private = "file")
_tab :: proc(p: ^_Lexer, req: ^Control_Request) -> Control_Parse_Error {
	ref, quoted := _take(p) or_return
	if !quoted && ref == "new" {
		req.verb = .Tab_New
		for _flag_next(p) {
			switch _keyword(p) or_return {
			case "--view":    req.view_id = _parse_id(_arg(p) or_return) or_return
			case "--group":   req.group = _arg(p) or_return
			case "--session":  req.session_id = _parse_id(_arg(p) or_return) or_return
			case "--peer":     req.peer = _arg(p) or_return
			case "--no-focus": req.no_focus = true
			case:              return .Extra_Args
			}
		}
		if len(req.peer) > 0 && req.session_id == 0 do return .Missing_Arg // a peer names where --session lives
		return .None
	}
	req.tab = ref
	switch _keyword(p) or_return {
	case "close":   req.verb = .Tab_Close
	case "detach":  req.verb = .Tab_Detach
	case "select":  req.verb = .Tab_Select
	case "ungroup": req.verb = .Tab_Ungroup
	case "rename":
		req.verb = .Tab_Rename
		if _flag_next(p) {
			if (_keyword(p) or_return) != "--auto" do return .Bad_Arg
			req.auto_rename = true
		} else {
			req.name = _name(p) or_return
		}
	case "move":
		req.verb = .Tab_Move
		to, to_quoted := _take(p) or_return
		if !to_quoted && to == "--group" {
			req.group = _arg(p) or_return
		} else {
			idx, is_num := decimal.parse_int(to)
			if to_quoted || !is_num || idx < 0 do return .Bad_Arg
			req.index = idx
		}
	case:
		return .Unknown_Verb
	}
	return .None
}

@(private = "file")
_popup :: proc(p: ^_Lexer, req: ^Control_Request) -> Control_Parse_Error {
	switch _keyword(p) or_return {
	case "new":
		req.verb = .Popup_New
		for _flag_next(p) {
			switch _keyword(p) or_return {
			case "--title":   req.name = _name(p) or_return
			case "--session": req.session_id = _parse_id(_arg(p) or_return) or_return
			case:             return .Extra_Args
			}
		}
	case "ls":
		req.verb = .Popup_Ls
		for _flag_next(p) {
			if (_keyword(p) or_return) != "--json" do return .Extra_Args
			req.json = true
		}
	case "close":
		req.verb = .Popup_Close
		req.session_id = _parse_id(_arg(p) or_return) or_return
	case:
		return .Unknown_Verb
	}
	return .None
}

@(private = "file")
_session :: proc(p: ^_Lexer, req: ^Control_Request) -> Control_Parse_Error {
	ref := _arg(p) or_return
	if ref != "." do req.session_id = _parse_id(ref) or_return
	if _flag_next(p) {
		if (_keyword(p) or_return) != "--peer" do return .Extra_Args
		req.peer = _arg(p) or_return
	}
	switch _keyword(p) or_return {
	case "attach": req.verb = .Session_Attach
	case "focus":  req.verb = .Session_Focus
	case "zoom":   req.verb = .Session_Zoom
	case "detach": req.verb = .Session_Detach
	case "close":  req.verb = .Session_Close
	case "swap":
		req.verb = .Session_Swap
		req.other_id = _parse_id(_arg(p) or_return) or_return
	case "split":
		req.verb = .Session_Split
		for _flag_next(p) {
			switch _keyword(p) or_return {
			case "--dir":
				switch _arg(p) or_return {
				case "h", "horizontal", "right": req.split_dir = .Horizontal
				case "v", "vertical", "down":    req.split_dir = .Vertical
				case:                            return .Bad_Direction
				}
			case "--ratio":
				r, ok := strconv.parse_f32(_arg(p) or_return)
				if !ok || !(r > 0.0 && r < 1.0) do return .Bad_Arg // NaN fails both
				req.ratio = r
			case "--session":
				req.other_id = _parse_id(_arg(p) or_return) or_return
			case "--no-focus":
				req.no_focus = true
			case:
				return .Extra_Args
			}
		}
	case:
		return .Unknown_Verb
	}
	return .None
}
