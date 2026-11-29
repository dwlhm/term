package term

// `termctl read --block last|<n>|id:<k>`: a finished block from the history
// tier (history.sock HISTORY_READ), also after `--until finish` (W3-4b3).

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import client "../../features/session_client"
import proto "../../features/session_proto"
import plat_ipc "../../platform/ipc"

READ_BLOCK_GRACE :: 5 * time.Second
READ_BLOCK_POLL  :: 50 * time.Millisecond
READ_EXIT_UNAVAILABLE :: 2

HISTORY_DOWN_TEXT :: "history is not running (finished blocks are kept by the history tier)"

Read_Block_Kind :: enum u8 { None, Last, Nth, Id }

Read_Block_Sel :: struct {
	sel: Read_Block_Kind,
	arg: u32,
}

Block_Json :: struct {
	id:         u32,
	command:    string,
	cwd:        string,
	exit:       Maybe(i32),
	status:     string,
	started_ms: i64,
	ended_ms:   i64,
	lines:      []string,
	truncated:  bool,
	gap:        bool,
	alt:        bool,
}

@(private = "package")
_parse_block_arg :: proc(args: []string, i: ^int, opts: ^Cli_Read_Options) -> bool {
	i^ += 1
	if i^ >= len(args) {
		opts.err_msg = "--block takes last, <n> or id:<k>"
		return false
	}
	return _parse_block_val(args[i^], opts)
}

@(private = "package")
_parse_block_val :: proc(v: string, opts: ^Cli_Read_Options) -> bool {
	kind := Read_Block_Kind.Nth
	num := v
	switch {
	case v == "last":
		opts.block = {.Last, 0}
		return true
	case strings.has_prefix(v, "id:"):
		kind, num = .Id, v[len("id:"):]
	}
	n, ok := strconv.parse_uint(num, 10)
	if !ok || n == 0 || n > uint(max(u32)) {
		opts.err_msg = "--block takes last, <n> (1 = last) or id:<k> (k >= 1)"
		return false
	}
	opts.block = {kind, u32(n)}
	return true
}

@(private = "package")
_validate_block_opts :: proc(opts: ^Cli_Read_Options) -> bool {
	if opts.block.sel == .None do return true
	if opts.elements || opts.last || opts.lines > 0 || opts.tail {
		opts.err_msg = "--block reads one finished block: not with --elements/--last/-n/--tail"
		return false
	}
	if opts.until_count == 0 do return true
	if opts.until_count != 1 || opts.untils[0].kind != .Finish || opts.block.sel != .Last {
		opts.err_msg = "--block takes only --until finish with --block last"
		return false
	}
	return true
}

@(private = "package")
_block_text :: proc(lines: []string, clean: bool) -> string {
	b := strings.builder_make(context.temp_allocator)
	for line in lines {
		strings.write_string(&b, app_clean_text(line, context.temp_allocator) if clean else line)
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

@(private = "package")
_block_json :: proc(session: u32, m: proto.History_Meta, lines: []string) -> string {
	exit: Maybe(i32)
	if m.has_exit_code do exit = m.exit_code
	out := struct {
		session: u32,
		block:   Block_Json,
	}{
		session = session,
		block = {
			id = m.id, command = m.command, cwd = m.cwd, exit = exit,
			status = proto.finish_status_name(m.status),
			started_ms = m.started_ns / 1_000_000, ended_ms = m.ended_ns / 1_000_000,
			lines = lines, truncated = m.truncated, gap = m.gap, alt = m.alt,
		},
	}
	b, _ := json.marshal(out, allocator = context.temp_allocator)
	return string(b)
}

@(private = "package")
_newer_block_id :: proc(items: []proto.History_Meta, after: u32) -> (id: u32, ok: bool) {
	if len(items) == 0 do return 0, false
	last := items[len(items) - 1].id
	return last, last > after
}

@(private = "package")
_block_fail :: proc(err: plat_ipc.Error) -> int {
	#partial switch err.kind {
	case .No_Server, .Closed:
		fmt.eprintfln("term: %s", HISTORY_DOWN_TEXT)
		return READ_EXIT_UNAVAILABLE
	case .Failed:
		if proto.Fail_Code(err.code) == .Not_Found {
			fmt.eprintfln("term: %s", err.reason)
			return 1
		}
	}
	return app_fail(err)
}

_cli_read_block :: proc(opts: Cli_Read_Options) -> int {
	h: client.History_Client
	if err := client.history_client_open(&h); err.kind != .None do return _block_fail(err)
	defer client.history_client_close(&h)
	if opts.until_count > 0 do return _cli_read_block_after_finish(&h, opts)
	return _print_block(&h, opts, _block_sel(opts.block.sel), opts.block.arg)
}

@(private = "file")
_block_sel :: proc(k: Read_Block_Kind) -> proto.History_Sel {
	#partial switch k {
	case .Nth: return .Nth
	case .Id:  return .Id
	}
	return .Last
}

@(private = "file")
_print_block :: proc(h: ^client.History_Client, opts: Cli_Read_Options, sel: proto.History_Sel, arg: u32) -> int {
	meta, lines, err := client.history_client_read_all(h, opts.id, sel, arg, context.temp_allocator)
	if err.kind != .None do return _block_fail(err)
	if opts.as_json {
		fmt.println(_block_json(opts.id, meta, lines))
	} else {
		os.write(os.stdout, transmute([]u8)_block_text(lines, opts.clean))
	}
	return 0
}

@(private = "file")
_last_block_id :: proc(h: ^client.History_Client, session: u32) -> (id: u32, err: plat_ipc.Error) {
	items: []proto.History_Meta
	items, err = client.history_client_list(h, session)
	if err.kind != .None do return 0, err
	if len(items) > 0 do id = items[len(items) - 1].id
	return id, {}
}

@(private = "file")
_cli_read_block_after_finish :: proc(h: ^client.History_Client, opts: Cli_Read_Options) -> int {
	before, err := _last_block_id(h, opts.id)
	if err.kind != .None do return _block_fail(err)
	c: plat_ipc.Client
	if oerr := proto.session_open(&c, .Cli, false); oerr.kind != .None do return app_fail(oerr)
	start := time.now()
	code := _cli_read_tail(&c, opts)
	plat_ipc.client_close(&c)
	if code != 0 do return code
	limit := READ_BLOCK_GRACE
	if opts.timeout_sec > 0 do limit = time.Duration(opts.timeout_sec * f64(time.Second))
	for {
		items, lerr := client.history_client_list(h, opts.id)
		if lerr.kind != .None do return _block_fail(lerr)
		if id, found := _newer_block_id(items, before); found {
			return _print_block(h, opts, .Id, id)
		}
		if time.since(start) >= limit do break
		time.sleep(READ_BLOCK_POLL)
	}
	fmt.eprintfln("term: timed out after %vs waiting for the finished block in history", f64(limit) / f64(time.Second))
	return AGENT_EXIT_TIMEOUT
}
