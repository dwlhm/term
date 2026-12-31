package cli

// CLI handler for `termctl send` (spec 4.5, S1–S31).
// Connects to core, sends batch ACT, and formats output.

import "core:fmt"
import "core:strings"
import "core:time"
import decimal "../../../packages/decimal"
import api "../../features/session_api"
import proto "../../../packages/session_wire"
import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"

app_cli_session_send :: proc(ref: string, args: []string) -> int {
	opts, ok := app_cli_parse_send(ref, args)
	if !ok {
		fmt.eprintln(opts.err_msg)
		return EXIT_USAGE
	}

	c: plat_ipc.Client
	if err := api.api_open(&c, false); err.kind != .None {
		return _fail_exit(err)
	}
	defer plat_ipc.client_close(&c)

	if len(opts.ref) > 0 {
		id, rerr := app_session_ref(&c, opts.ref)
		if rerr.code != EXIT_OK do return app_session_ref_fail(rerr)
		opts.id = id
	}
	res, err := api.api_act_batch(&c, opts.id, opts.items[:], 5 * time.Second)
	if err.kind != .None do return _fail_exit(err)

	mark := send_mark_text(send_mark_of(res))
	if opts.as_json {
		fmt.printfln("{{\"session\":%d,\"gen\":%d,\"mark\":%q}}", opts.id, res.input_gen, mark)
	} else if opts.mark {
		fmt.println(mark)
	}
	return EXIT_OK
}

@(private = "file")
_fail_exit :: proc(err: plat_ipc.Error) -> int {
	#partial switch err.kind {
	case .None: return EXIT_OK
	case .Interrupted: return EXIT_INTERRUPTED
	case .No_Server:
		fmt.eprintln("termctl: no session is running")
		return EXIT_USAGE
	case .Permission_Denied:
		fmt.eprintfln("termctl: %s", rt.error_text(err))
		return EXIT_REJECTED
	case .Closed:
		fmt.eprintln("termctl: the session core went away")
		return EXIT_USAGE
	}
	fmt.eprintfln("term: %s", rt.error_text(err))
	#partial switch err.kind {
	case .Failed:
		switch proto.Fail_Code(err.code) {
		case .Not_Found: return EXIT_ERROR
		case .Exited: return EXIT_EXITED
		case .Bad_Request, .Spawn_Failed: return EXIT_ERROR
		case .Busy, .Unsupported, .Forbidden: return EXIT_REJECTED
		case .Timeout: return EXIT_TIMEOUT
		case .Name_Taken: return EXIT_USAGE
		}
	}
	return EXIT_ERROR
}

_parse_btn :: proc(args: []string, i: ^int) -> u8 {
	if i^ + 1 < len(args) {
		switch args[i^ + 1] {
		case "left":   i^ += 1; return 0
		case "right":  i^ += 1; return 1
		case "middle": i^ += 1; return 2
		}
	}
	return 0
}

_parse_target :: proc(s: string) -> proto.Act_Target {
	if strings.has_prefix(s, "@e") {
		v, num_ok := decimal.parse_u32(s[2:])
		if num_ok && v > 0 {
			return {kind = .Ref, ref = v}
		}
	}
	comma := strings.index_byte(s, ',')
	if comma > 0 {
		r, r_ok := decimal.parse_u32(s[:comma])
		c, c_ok := decimal.parse_u32(s[comma + 1:])
		if r_ok && c_ok && r <= u32(max(u16)) && c <= u32(max(u16)) {
			return {kind = .Pos, row = u16(r), col = u16(c)}
		}
	}
	return {kind = .Text, text = s}
}
