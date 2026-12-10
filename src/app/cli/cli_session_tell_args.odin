package cli

// Argument parsing and IPC call helpers for `termctl tell` and `termctl queue`.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:time"
import proto "../../features/session_proto"
import plat_ipc "../../../packages/ipc"
import api "../../features/session_api"

AGENT_EXIT_EXITED   :: 4
AGENT_EXIT_REJECTED :: 5
QUEUE_GRACE_MS      :: 5000

Queue_Flag :: enum u8 {
	Json,
	Urgency,
	Timeout,
	Done,
	Cancel,
	State,
	Since,
	Max,
	No_Wait,
	For,
	Max_Claim,
	Cap,
}
Queue_Flags :: bit_set[Queue_Flag]

QUEUE_VALUED :: Queue_Flags{.Urgency, .Timeout, .Done, .State, .Since, .Max, .For, .Max_Claim, .Cap}

Queue_Args :: struct {
	words:       [dynamic]string,
	set:         Queue_Flags,
	urgency:     proto.Queue_Urgency,
	timeout_ms:  u32,
	done_result: proto.Queue_Done_Result,
	state:       proto.Queue_State,
	since_raw:   string,
	max_count:   u32,
	wait_for:    proto.Queue_Wait_For,
	max_claim:   u32,
	cap:         u32,
}

_queue_parse :: proc(verb: string, args: []string, takes: Queue_Flags) -> (a: Queue_Args, ok: bool) {
	a.words = make([dynamic]string, context.temp_allocator)
	for i := 0; i < len(args); i += 1 {
		flag, is_flag := _queue_flag(args[i])
		if !is_flag {
			if len(args[i]) > 1 && args[i][0] == '-' && args[i] != "-" {
				fmt.eprintfln("termctl: %s: unknown option %s", verb, args[i])
				return {}, false
			}
			append(&a.words, args[i])
			continue
		}
		if flag not_in takes {
			fmt.eprintfln("termctl: %s does not take %s", verb, args[i])
			return {}, false
		}
		a.set += {flag}
		if flag not_in QUEUE_VALUED do continue
		if i + 1 >= len(args) {
			fmt.eprintfln("termctl: %s needs a value", args[i])
			return {}, false
		}
		i += 1
		if !_queue_flag_value(&a, flag, args[i]) {
			fmt.eprintfln("termctl: bad value for %s: %q", args[i - 1], args[i])
			return {}, false
		}
	}
	return a, true
}

@(private = "file")
_queue_flag :: proc(s: string) -> (Queue_Flag, bool) {
	switch s {
	case "--json":         return .Json, true
	case "--urgency":      return .Urgency, true
	case "--timeout", "-t": return .Timeout, true
	case "--done":         return .Done, true
	case "--cancel":       return .Cancel, true
	case "--state":        return .State, true
	case "--since":        return .Since, true
	case "--max":          return .Max, true
	case "--no-wait":      return .No_Wait, true
	case "--for":          return .For, true
	case "--max-claim":    return .Max_Claim, true
	case "--cap":          return .Cap, true
	}
	return {}, false
}

@(private = "file")
_queue_flag_value :: proc(a: ^Queue_Args, flag: Queue_Flag, s: string) -> bool {
	#partial switch flag {
	case .Urgency:
		u, ok := proto.queue_urgency_parse(s)
		a.urgency = u
		return ok
	case .Timeout:
		ms, ok := _queue_parse_timeout_ms(s)
		a.timeout_ms = ms
		return ok
	case .Done:
		switch s {
		case "ok":   a.done_result = .Ok; return true
		case "fail": a.done_result = .Fail; return true
		}
		return false
	case .State:
		st, ok := proto.queue_state_parse(s)
		a.state = st
		return ok
	case .Since:
		a.since_raw = s
		return len(s) > 0
	case .Max:
		v, ok := api.api_parse_id(s)
		a.max_count = v
		return ok && v <= proto.QUEUE_MAX_CLAIM_MAX
	case .For:
		switch s {
		case "done":  a.wait_for = .Done; return true
		case "reply": a.wait_for = .Reply; return true
		}
		return false
	case .Max_Claim:
		v, ok := api.api_parse_id(s)
		a.max_claim = v
		return ok && v <= proto.QUEUE_MAX_CLAIM_MAX
	case .Cap:
		v, ok := api.api_parse_id(s)
		a.cap = v
		return ok && v <= proto.QUEUE_CAP_MAX
	}
	return false
}

_queue_parse_timeout_ms :: proc(s: string) -> (u32, bool) {
	if dur, ok := app_parse_duration(s); ok {
		ms := time.duration_milliseconds(dur)
		if ms < 1 || ms > f64(max(u32)) do return 0, false
		return u32(ms), true
	}
	sec, ok := strconv.parse_f64(s)
	if !ok || !(sec > 0 && sec <= f64(max(u32)) / 1000.0) do return 0, false // NaN fails both
	return max(u32(1), u32(sec * 1000.0)), true
}

_req_text :: proc(arg: string) -> (string, bool) {
	if arg != "-" do return arg, true
	data, err := os.read_entire_file(os.stdin, context.temp_allocator)
	if err != nil {
		fmt.eprintln("termctl: cannot read stdin")
		return "", false
	}
	return string(data), true
}

_queue_self_or_arg :: proc(c: ^plat_ipc.Client, words: []string) -> (sid: u32, ok: bool) {
	if len(words) == 1 {
		id, err := app_session_ref(c, words[0])
		if err.code != 0 {
			_ = app_session_ref_fail(err)
			return 0, false
		}
		return id, true
	}
	if id, inside := app_agent_self_id(); inside do return id, true
	fmt.eprintln("termctl: which session? (pass <id|name> or run inside a term session)")
	return 0, false
}

_queue_call :: proc(kind: u8, body: []u8, timeout := plat_ipc.CALL_DEFAULT) -> (answer: []u8, code: int) {
	c: plat_ipc.Client
	if err := proto.session_open(&c, .Cli, false); err.kind != .None {
		return nil, _queue_fail(err)
	}
	defer plat_ipc.client_close(&c)
	return _queue_call_on(&c, kind, body, timeout)
}

_queue_call_on :: proc(c: ^plat_ipc.Client, kind: u8, body: []u8, timeout := plat_ipc.CALL_DEFAULT) -> (answer: []u8, code: int) {
	a, err := plat_ipc.client_call(c, kind, body, {timeout = timeout})
	if err.kind != .None do return nil, _queue_fail(err)
	return slice.clone(a.body, context.temp_allocator), 0
}

_queue_fail :: proc(err: plat_ipc.Error) -> int {
	#partial switch err.kind {
	case .None:        return 0
	case .Interrupted: return 130
	}
	fmt.eprintfln("termctl: %s", proto.error_text(err))
	#partial switch err.kind {
	case .No_Server, .Closed: return 2
	case .Failed:
		switch proto.Fail_Code(err.code) {
		case .Timeout:                   return AGENT_EXIT_TIMEOUT
		case .Exited:                    return AGENT_EXIT_EXITED
		case .Busy, .Forbidden, .Unsupported: return AGENT_EXIT_REJECTED
		case .Not_Found, .Bad_Request, .Spawn_Failed: return 1
		case .Name_Taken:                          return 2
		}
	}
	return 1
}
