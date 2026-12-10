package cli

// G-L7: an owner links its own sessions to a named guest by adding their ids
// to every session class in the guest's contract file (Own ∪ target list).

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sys/posix"
import program "../../features/program"
import proto "../../features/session_proto"
import plat_ipc "../../../packages/ipc"

Grant_Session_List :: proc(data: rawptr) -> (ids: []u32, code: int)

app_cli_grant_link :: proc(p: Grant_Allow_Parse, ask: Grant_Auth, ask_data: rawptr, list: Grant_Session_List, list_data: rawptr) -> int {
	if problem := _grant_link_args_problem(p); problem != "" {
		fmt.eprintfln("termd grant allow: %s", problem)
		return EXIT_USAGE
	}
	path, ok := grant_path(p.name)
	if !ok do return EXIT_USAGE
	if !os.exists(path) {
		fmt.eprintfln("termd grant allow: %s: grant not found (Not_Found); create it first with --class", p.name)
		return EXIT_ERROR
	}
	src, read_ok := _grant_link_read(path)
	if !read_ok do return EXIT_USAGE
	c, deadline, eval_ok := _grant_link_eval(src, path)
	if !eval_ok do return EXIT_USAGE
	add := len(p.sessions) > 0
	requested := p.sessions if add else p.unlink_sessions
	ids, code := list(list_data)
	if code != EXIT_OK {
		fmt.eprintln("termd grant allow: cannot list owner sessions (core unavailable)")
		return EXIT_ERROR
	}
	if !_grant_link_known(ids, requested) do return EXIT_ERROR
	if !add && !_grant_link_narrowable(c) do return EXIT_ERROR
	linked := _grant_linked_source(c, deadline, requested, add)
	if code = _grant_link_auth(p.name, add, ask, ask_data); code != EXIT_OK do return code
	if !grant_write(path, linked) {
		fmt.eprintfln("termd grant allow: cannot write %s", path)
		return EXIT_ERROR
	}
	fmt.printfln("%s (%s)", path, _grant_expiry_text(deadline))
	return EXIT_OK
}

@(private = "file")
_grant_link_args_problem :: proc(p: Grant_Allow_Parse) -> string {
	if len(p.sessions) > 0 && len(p.unlink_sessions) > 0 do return "--session and --unlink-session cannot be combined"
	if len(p.classes) > 0 || p.for_d != "" || p.always || p.replace do return "--session edits an existing grant; use --class to create one"
	return ""
}

@(private = "file")
_grant_link_read :: proc(path: string) -> (src: string, ok: bool) {
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		fmt.eprintfln("termd grant allow: cannot read %s", path)
		return "", false
	}
	return string(data), true
}

@(private = "file")
_grant_link_eval :: proc(src, path: string) -> (c: proto.Contract, deadline: i64, ok: bool) {
	found_deadline, found, valid := grant_deadline(src)
	if found && !valid {
		fmt.eprintfln("termd grant allow: %s: invalid expires_at", path)
		return {}, 0, false
	}
	res := program.contract_eval(src, path)
	if !res.ok {
		fmt.eprintfln("termd grant allow: %s: %s", path, res.err)
		return {}, 0, false
	}
	return res.contract, found_deadline, true
}

@(private = "file")
_grant_link_known :: proc(ids, requested: []u32) -> bool {
	for want in requested {
		if !_grant_id_in(ids, want) {
			fmt.eprintfln("termd grant allow: session %d does not exist", want)
			return false
		}
	}
	return true
}

@(private = "file")
_grant_link_narrowable :: proc(c: proto.Contract) -> bool {
	for _, cls in proto.GRANT_CLASSES {
		if cls == .Spawn do continue
		entry := _grant_sess_entry(c, cls)
		if entry.omitted do continue
		if entry.rule.sessions.any {
			fmt.eprintln("termd grant allow: cannot unlink a session from a class with sessions = any")
			return false
		}
	}
	return true
}

@(private = "file")
_grant_link_auth :: proc(name: string, add: bool, ask: Grant_Auth, data: rawptr) -> int {
	if !add do return EXIT_OK
	_, err := ask(fmt.tprintf("termd grant allow %s --session", name), posix.STDIN_FILENO, data)
	if err != .None {
		fmt.eprintfln("termd grant allow: Auth_Failed (%s)", _grant_auth_text(err))
		return EXIT_REJECTED
	}
	return EXIT_OK
}

@(private = "file")
_grant_id_in :: proc(ids: []u32, id: u32) -> bool {
	for x in ids do if x == id do return true
	return false
}

@(private = "file")
_grant_linked_source :: proc(c: proto.Contract, deadline: i64, ids: []u32, add: bool) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "return term.contract {\n")
	if deadline != 0 do fmt.sbprintf(&b, "  expires_at = %d,\n", deadline)
	if len(c.guests) > 0 {
		strings.write_string(&b, "  guests = {")
		for g, i in c.guests {
			if i > 0 do strings.write_string(&b, ", ")
			strings.write_string(&b, _guest_lua_quote(g))
		}
		strings.write_string(&b, " },\n")
	}
	strings.write_string(&b, "  allow = {\n")
	for _, cls in proto.GRANT_CLASSES {
		if cls == .Spawn {
			if c.spawn.omitted do continue
			exp := proto.format_expiry(c.spawn.rule.expiry, context.temp_allocator)
			fmt.sbprintf(&b, "    spawn = {{ max = %d, expiry = %s, }},\n", c.spawn.rule.max.limit, _guest_lua_quote(exp))
			continue
		}
		entry := _grant_sess_entry(c, cls)
		if entry.omitted do continue
		fmt.sbprintf(&b, "    %s = {{ sessions = ", proto.GRANT_CLASSES[cls])
		_sessions_expr(&b, entry.rule.sessions, ids, add)
		exp := proto.format_expiry(entry.rule.expiry, context.temp_allocator)
		fmt.sbprintf(&b, ", expiry = %s, }},\n", _guest_lua_quote(exp))
	}
	strings.write_string(&b, "  },\n}\n")
	return strings.to_string(b)
}

@(private = "file")
_grant_sess_entry :: proc(c: proto.Contract, cls: proto.Grant_Class) -> proto.Entry(proto.Sess_Rule) {
	switch cls {
	case .Observe: return c.observe
	case .Act:     return c.act
	case .Kill:    return c.kill
	case .Shape:   return c.shape
	case .Message: return c.message
	case .Spawn:
	}
	return {omitted = true}
}

@(private = "file")
_sessions_expr :: proc(b: ^strings.Builder, sf: proto.Sessions_Field, ids: []u32, add: bool) {
	if sf.any {
		strings.write_string(b, "any")
		return
	}
	parts := make([dynamic]string, context.temp_allocator)
	if sf.own || add do append(&parts, "own = true")
	for t in sf.targets {
		if t.id > 0 && _grant_id_in(ids, t.id) {
			if add do continue
		} else {
			append(&parts, _grant_target_text(t))
		}
	}
	if add {
		for id in ids {
			if !_grant_target_has_id(sf.targets, id) do append(&parts, fmt.tprintf("%d", id))
		}
	}
	if len(sf.owned_targets) > 0 {
		owned := strings.builder_make(context.temp_allocator)
		strings.write_string(&owned, "owned = {")
		for t, i in sf.owned_targets {
			if i > 0 do strings.write_string(&owned, ", ")
			strings.write_string(&owned, _grant_target_text(t))
		}
		strings.write_string(&owned, "}")
		append(&parts, strings.to_string(owned))
	}
	strings.write_string(b, "{ ")
	strings.write_string(b, strings.join(parts[:], ", ", context.temp_allocator))
	strings.write_string(b, " }")
}

@(private = "file")
_grant_target_text :: proc(t: proto.Session_Target) -> string {
	return t.id > 0 ? fmt.tprintf("%d", t.id) : _guest_lua_quote(t.name)
}

@(private = "file")
_grant_target_has_id :: proc(targets: []proto.Session_Target, id: u32) -> bool {
	for t in targets do if t.id == id do return true
	return false
}

grant_linked_sessions :: proc(c: proto.Contract, allocator := context.temp_allocator) -> []string {
	ids := make([dynamic]u32, allocator)
	for _, cls in proto.GRANT_CLASSES {
		if cls == .Spawn do continue
		entry := _grant_sess_entry(c, cls)
		if entry.omitted do continue
		for t in entry.rule.sessions.targets {
			if t.id > 0 && !_grant_id_in(ids[:], t.id) do append(&ids, t.id)
		}
	}
	slice.sort(ids[:])
	out := make([]string, len(ids), allocator)
	for id, i in ids do out[i] = strings.clone(fmt.tprintf("%d", id), allocator)
	return out
}

_grant_core_sessions :: proc(data: rawptr) -> (ids: []u32, code: int) {
	_ = data
	body, call_code := app_agent_call(proto.MSG_LIST, nil)
	if call_code != 0 do return nil, EXIT_ERROR
	r := plat_ipc.wire_reader(body)
	n := int(plat_ipc.wr_u32(&r))
	if !r.ok || n < 0 || n > 4096 do return nil, EXIT_ERROR
	ids = make([]u32, n, context.temp_allocator)
	for i in 0 ..< n {
		ids[i] = proto.dec_row(&r).id
	}
	if !r.ok do return nil, EXIT_ERROR
	return ids, EXIT_OK
}
