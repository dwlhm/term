package term

// `termctl guest --allow`: each kelas:field=nilai spec becomes term.contract
// Lua source, so one evaluator (program.contract_eval) decides what it means.

import "core:fmt"
import "core:strings"
import proto "../../features/session_proto"

// _guest_allow_source transcribes flags into Lua; contract_eval is the only
// evaluator. Bad syntax becomes a Lua error(), so check's wording stays shared.
guest_allow_source :: proc(specs: []string) -> string {
	errs: strings.Builder
	fields: [6]strings.Builder
	strings.builder_init(&errs)
	for i := 0; i < len(fields); i += 1 do strings.builder_init(&fields[i])

	for spec in specs {
		for entry in strings.split(spec, ",", context.temp_allocator) {
			_guest_allow_entry(&errs, &fields, strings.trim_space(entry))
		}
	}
	b: strings.Builder
	strings.builder_init(&b)
	strings.write_string(&b, strings.to_string(errs))
	strings.write_string(&b, "return term.contract {\n  allow = {\n")
	for i := 0; i < len(fields); i += 1 {
		body := strings.to_string(fields[i])
		if len(body) == 0 do continue
		fmt.sbprintf(&b, "    %s = {{%s}},\n", proto.GRANT_CLASSES[proto.Grant_Class(i)], body)
	}
	strings.write_string(&b, "  },\n}\n")
	return strings.to_string(b)
}

@(private = "file")
_guest_allow_entry :: proc(errs: ^strings.Builder, fields: ^[6]strings.Builder, entry: string) {
	colon := strings.index_byte(entry, ':')
	if colon < 0 {
		_guest_lua_error(errs, fmt.tprintf("bad --allow entry '%s' (use class:field=value)", entry))
		return
	}
	name := strings.trim_space(entry[:colon])
	cls, ok := proto.grant_class_from_string(name)
	if !ok {
		_guest_lua_error(errs, fmt.tprintf("unknown grant class '%s'", name))
		return
	}
	for part in strings.split(entry[colon + 1:], ";", context.temp_allocator) {
		_guest_allow_field(errs, &fields[int(cls)], cls, strings.trim_space(part))
	}
}

@(private = "file")
_guest_allow_field :: proc(errs: ^strings.Builder, b: ^strings.Builder, cls: proto.Grant_Class, part: string) {
	if len(part) == 0 {
		_guest_lua_error(errs, "unknown --allow field ''")
		return
	}
	eq := strings.index_byte(part, '=')
	if eq < 0 || eq == 0 {
		_guest_lua_error(errs, fmt.tprintf("--allow field '%s' needs =value", part))
		return
	}
	name, value := strings.trim_space(part[:eq]), strings.trim_space(part[eq + 1:])
	if len(value) == 0 do return // the evaluator reports the empty field
	switch name {
	case "expiry":
		fmt.sbprintf(b, "expiry = %s, ", _guest_lua_quote(value))
	case "max":
		if _guest_digits(value) do fmt.sbprintf(b, "max = %s, ", value)
		else do fmt.sbprintf(b, "max = %s, ", _guest_lua_quote(value))
	case "sessions":
		if cls == .Spawn {
			_guest_lua_error(errs, "class 'spawn' has no sessions field")
			return
		}
		list, ok := _guest_sessions_lua(value)
		if !ok {
			_guest_lua_error(errs, fmt.tprintf("invalid sessions '%s'", value))
			return
		}
		fmt.sbprintf(b, "sessions = %s, ", list)
	case:
		_guest_lua_error(errs, fmt.tprintf("unknown --allow field '%s' for class '%s'", name, proto.GRANT_CLASSES[cls]))
	}
}

@(private = "file")
_guest_sessions_lua :: proc(value: string) -> (source: string, ok: bool) {
	if value == "own" || value == "any" do return _guest_lua_quote(value), true
	b: strings.Builder
	strings.builder_init(&b)
	strings.write_byte(&b, '{')
	parts := strings.split(value, "+", context.temp_allocator)
	for p, i in parts {
		part := strings.trim_space(p)
		if len(part) == 0 do return "", false
		if i > 0 do strings.write_string(&b, ", ")
		if _guest_digits(part) do strings.write_string(&b, part)
		else do strings.write_string(&b, _guest_lua_quote(part))
	}
	strings.write_byte(&b, '}')
	return strings.to_string(b), true
}

@(private = "file")
_guest_digits :: proc(s: string) -> bool {
	if len(s) == 0 do return false
	for c in s do if c < '0' || c > '9' do return false
	return true
}

@(private = "file")
_guest_lua_error :: proc(b: ^strings.Builder, msg: string) {
	fmt.sbprintf(b, "error(%s)\n", _guest_lua_quote(msg))
}

// Lua string literals understand \ddd, but fmt's %q does not emit them.
@(private = "file")
_guest_lua_quote :: proc(s: string) -> string {
	b: strings.Builder
	strings.builder_init(&b)
	strings.write_byte(&b, '"')
	for i := 0; i < len(s); i += 1 {
		c := s[i]
		switch c {
		case '\\': strings.write_string(&b, "\\\\")
		case '"':  strings.write_string(&b, "\\\"")
		case '\n': strings.write_string(&b, "\\n")
		case '\r': strings.write_string(&b, "\\r")
		case '\t': strings.write_string(&b, "\\t")
		case:
			if c < 0x20 do fmt.sbprintf(&b, "\\%d", c)
			else do strings.write_byte(&b, c)
		}
	}
	strings.write_byte(&b, '"')
	return strings.to_string(b)
}
