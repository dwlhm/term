package cli

// `termctl mouse [id|name] click|scroll <col> <row> [--button left|middle|right] [--up|--down] [--json]`:
// sends MSG_ACT Act_Mouse to a session: a click when the program has mouse
// reporting enabled, a wheel step wherever the GUI's wheel would send one
// (input_encode.wheel_route).

import "core:fmt"
import "core:strings"
import decimal "../../../packages/decimal"
import api "../../features/session_api"
import proto "../../../packages/session_wire"
import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"

Cli_Mouse_Options :: struct {
	id:      u32,
	ref:     string,
	scroll:  bool,
	col:     u16,
	row:     u16,
	button:  u8, // Act_Mouse: 0 left, 1 middle, 2 right
	up:      bool,
	as_json: bool,
	err_msg: string,
}

@(private = "file")
_Mouse_Parse_State :: struct {
	has_button: bool,
	has_up:     bool,
	has_down:   bool,
}

app_cli_parse_mouse :: proc(ref: string, args: []string) -> (opts: Cli_Mouse_Options, ok: bool) {
	if len(ref) == 0 {
		opts.err_msg = "usage: termctl <id|name|.> mouse click|scroll <col> <row> [options]"
		return opts, false
	}
	if ref == "." {
		self_id, inside := app_agent_self_id()
		if !inside {
			opts.err_msg = "termctl: '.' requires $TERM_SESSION_ID (not inside a term session)"
			return opts, false
		}
		opts.id = self_id
	} else {
		opts.ref = ref
		if v, id_ok := api.api_parse_id(ref); id_ok do opts.id = v
	}
	pos: [3]string
	npos := 0
	st: _Mouse_Parse_State
	for i := 0; i < len(args); i += 1 {
		a := args[i]
		if strings.has_prefix(a, "-") {
			if !_parse_mouse_flag(args, &i, &opts, &st) do return opts, false
		} else {
			if npos >= len(pos) {
				opts.err_msg = "usage: termctl <id|name|.> mouse click|scroll <col> <row> [options]"
				return opts, false
			}
			pos[npos] = a
			npos += 1
		}
	}
	if !_parse_mouse_positionals(pos[:npos], &opts) do return opts, false
	return opts, _validate_mouse_opts(&opts, st)
}

@(private = "file")
_parse_mouse_flag :: proc(
	args: []string,
	i: ^int,
	opts: ^Cli_Mouse_Options,
	st: ^_Mouse_Parse_State,
) -> bool {
	a := args[i^]
	switch {
	case a == "--button":
		if i^ + 1 >= len(args) {
			opts.err_msg = "--button takes left, middle, or right"
			return false
		}
		i^ += 1
		return _parse_mouse_btn(args[i^], opts, st)
	case strings.has_prefix(a, "--button="):
		return _parse_mouse_btn(a[len("--button="):], opts, st)
	case a == "--up":   st.has_up = true; opts.up = true
	case a == "--down": st.has_down = true; opts.up = false
	case a == "--json": opts.as_json = true
	case a == "--output" || strings.has_prefix(a, "--output="):
		val := a[len("--output="):] if strings.has_prefix(a, "--output=") else ""
		if a == "--output" {
			if i^ + 1 >= len(args) {
				opts.err_msg = "--output takes text or json"
				return false
			}
			i^ += 1
			val = args[i^]
		}
		if val != "json" && val != "text" {
			opts.err_msg = "--output takes text or json"
			return false
		}
		opts.as_json = val == "json"
	case:
		opts.err_msg = fmt.tprintf("unknown option: %s", a)
		return false
	}
	return true
}

@(private = "file")
_parse_mouse_btn :: proc(val: string, opts: ^Cli_Mouse_Options, st: ^_Mouse_Parse_State) -> bool {
	st.has_button = true
	switch val {
	case "left":   opts.button = 0
	case "middle": opts.button = 1
	case "right":  opts.button = 2
	case:
		opts.err_msg = "--button takes left, middle, or right"
		return false
	}
	return true
}

@(private = "file")
_parse_mouse_positionals :: proc(pos: []string, opts: ^Cli_Mouse_Options) -> bool {
	if len(pos) != 3 {
		opts.err_msg = "usage: termctl <id|name|.> mouse click|scroll <col> <row> [options]"
		return false
	}
	switch pos[0] {
	case "click":  opts.scroll = false
	case "scroll": opts.scroll = true
	case:
		opts.err_msg = "mouse action must be click or scroll"
		return false
	}
	col, col_ok := _parse_mouse_coord(pos[1])
	row, row_ok := _parse_mouse_coord(pos[2])
	if !col_ok || !row_ok {
		opts.err_msg = "col and row must be positive integers"
		return false
	}
	opts.col, opts.row = col, row
	return true
}

@(private = "file")
_parse_mouse_coord :: proc(s: string) -> (u16, bool) {
	v, ok := decimal.parse_u32(s)
	return u16(v), ok && v >= 1 && v <= u32(max(u16))
}

@(private = "file")
_validate_mouse_opts :: proc(opts: ^Cli_Mouse_Options, st: _Mouse_Parse_State) -> bool {
	if st.has_up && st.has_down {
		opts.err_msg = "cannot use both --up and --down"
		return false
	}
	if opts.scroll && st.has_button {
		opts.err_msg = "--button is only valid for click"
		return false
	}
	if !opts.scroll && (st.has_up || st.has_down) {
		opts.err_msg = "--up/--down is only valid for scroll"
		return false
	}
	return true
}

app_cli_session_mouse :: proc(ref: string, args: []string) -> int {
	opts, ok := app_cli_parse_mouse(ref, args)
	if !ok {
		fmt.eprintln(opts.err_msg)
		return EXIT_USAGE
	}

	c: plat_ipc.Client
	if err := api.api_open(&c, false); err.kind != .None {
		return _mouse_fail_exit(err)
	}
	defer plat_ipc.client_close(&c)

	if len(opts.ref) > 0 {
		id, rerr := app_session_ref(&c, opts.ref)
		if rerr.code != EXIT_OK do return app_session_ref_fail(rerr)
		opts.id = id
	}
	gen, code := _mouse_send(&c, opts)
	if code != EXIT_OK do return code
	if opts.as_json {
		fmt.printfln("{{\"session\":%d,\"gen\":%d}}", opts.id, gen)
	}
	return EXIT_OK
}

@(private = "file")
_mouse_send :: proc(c: ^plat_ipc.Client, opts: Cli_Mouse_Options) -> (u64, int) {
	if opts.scroll {
		m := proto.Act_Mouse{
			kind   = 3 if opts.up else 4,
			button = 3,
			col    = opts.col,
			row    = opts.row,
		}
		gen, err := api.api_act_mouse(c, opts.id, m)
		// The core says why a wheel went nowhere (a view scroll, ?1007 l).
		if err.kind != .None do return 0, _act_cli_fail_exit(err, "")
		return gen, EXIT_OK
	}
	press := proto.Act_Mouse{kind = 0, button = opts.button, col = opts.col, row = opts.row}
	gen, err := api.api_act_mouse(c, opts.id, press)
	if err.kind != .None do return 0, _mouse_fail_exit(err)
	rel := proto.Act_Mouse{kind = 1, button = opts.button, col = opts.col, row = opts.row}
	gen2, rel_err := api.api_act_mouse(c, opts.id, rel)
	if rel_err.kind == .None do return gen2, EXIT_OK
	if rel_err.kind == .Failed && proto.Fail_Code(rel_err.code) == .Unsupported do return gen, EXIT_OK
	return 0, _mouse_fail_exit(rel_err)
}

@(private = "file")
_mouse_fail_exit :: proc(err: plat_ipc.Error) -> int {
	return _act_cli_fail_exit(err, "the program does not take the mouse")
}

@(private = "package")
_act_cli_fail_exit :: proc(err: plat_ipc.Error, unsupported_msg: string) -> int {
	#partial switch err.kind {
	case .None:        return EXIT_OK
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
	if len(unsupported_msg) > 0 && err.kind == .Failed && proto.Fail_Code(err.code) == .Unsupported {
		fmt.eprintfln("termctl: %s", unsupported_msg)
		return EXIT_REJECTED
	}
	fmt.eprintfln("termctl: %s", rt.error_text(err))
	if err.kind == .Failed {
		switch proto.Fail_Code(err.code) {
		case .Not_Found, .Bad_Request, .Spawn_Failed: return EXIT_ERROR
		case .Timeout:                                return EXIT_TIMEOUT
		case .Exited:                                 return EXIT_EXITED
		case .Busy, .Unsupported, .Forbidden:         return EXIT_REJECTED
		case .Name_Taken:                             return EXIT_USAGE
		}
	}
	return EXIT_ERROR
}
