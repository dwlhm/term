package term

// The arguments of the request verbs (tell, result, next, answer, progress):
// one parser, each verb naming the flags it takes; anything else is an error.

import "core:fmt"
import "core:os"
import "core:strconv"

Req_Flag :: enum u8 { Json, Async, Timeout, Parent, Wait, Follow, Cancel, Failed, Session }
Req_Flags :: bit_set[Req_Flag]

REQ_VALUED :: Req_Flags{.Timeout, .Parent, .Session} // flags followed by a value

Req_Args :: struct {
	words:     [dynamic]string, // positionals, in order
	set:       Req_Flags,       // the flags given
	timeout_s: f64,
	parent:    u64,
	session:   u32,
}

// _req_parse reads args; ok = false after printing why.
_req_parse :: proc(verb: string, args: []string, takes: Req_Flags) -> (a: Req_Args, ok: bool) {
	a.words = make([dynamic]string, context.temp_allocator)
	for i := 0; i < len(args); i += 1 {
		flag, is_flag := _req_flag(args[i])
		if !is_flag {
			append(&a.words, args[i])
			continue
		}
		if flag not_in takes {
			fmt.eprintfln("term: %s does not take %s (term session %s --help)", verb, args[i], verb)
			return
		}
		a.set += {flag}
		if flag not_in REQ_VALUED do continue
		if i + 1 >= len(args) {
			fmt.eprintfln("term: %s needs a value", args[i])
			return
		}
		i += 1
		if !_req_value(&a, flag, args[i]) {
			fmt.eprintfln("term: bad value for %s: %q", args[i - 1], args[i])
			return
		}
	}
	return a, true
}

@(private = "file")
_req_flag :: proc(s: string) -> (Req_Flag, bool) {
	switch s {
	case "--json":    return .Json, true
	case "--async":   return .Async, true
	case "-t":        return .Timeout, true
	case "--parent":  return .Parent, true
	case "--wait":    return .Wait, true
	case "--follow":  return .Follow, true
	case "--cancel":  return .Cancel, true
	case "--failed":  return .Failed, true
	case "--session": return .Session, true
	}
	return {}, false
}

@(private = "file")
_req_value :: proc(a: ^Req_Args, flag: Req_Flag, s: string) -> bool {
	#partial switch flag {
	case .Timeout:
		v, ok := strconv.parse_f64(s)
		a.timeout_s = v
		return ok && v > 0 && v <= f64(max(u32) / 1000)
	case .Parent:
		v, ok := strconv.parse_u64(s)
		a.parent = v
		return ok && v > 0
	case .Session:
		v, ok := _parse_id(s)
		a.session = v
		return ok
	}
	return false
}

// _req_text: "-" reads the text from stdin (long or multi-line text).
_req_text :: proc(arg: string) -> (string, bool) {
	if arg != "-" do return arg, true
	data, err := os.read_entire_file(os.stdin, context.temp_allocator)
	if err != nil {
		fmt.eprintln("term: cannot read stdin")
		return "", false
	}
	return string(data), true
}

// _req_id parses a request id.
_req_id :: proc(s: string) -> (u64, bool) {
	v, ok := strconv.parse_u64(s)
	if !ok || v == 0 do fmt.eprintfln("term: not a request id: %q", s)
	return v, ok && v > 0
}

// _req_session: --session, else the caller's own session ($TERM_SESSION_ID).
_req_session :: proc(a: Req_Args) -> (u32, bool) {
	if .Session in a.set do return a.session, true
	if id, inside := app_agent_self_id(); inside do return id, true
	fmt.eprintln("term: which session? (--session <id>, or run it inside a term session)")
	return 0, false
}
