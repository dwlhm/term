package cli

// `termctl snapshot <id|name>`: the parsed screen and the elements found on
// it (for writing programs); --save writes it as JSON, which p:screen_load
// reads back.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import decimal "../../../packages/decimal"
import model "../../../packages/headless/elements"
import proto "../../../packages/session_wire"
import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"
import api "../../features/session_api"
import codec "../../../packages/ipc/codec"

app_cli_session_snapshot :: proc(ref: string, args: []string) -> int {
	id, history, resolved_ref, as_json, save, ok := _parse_snapshot_args(ref, args)
	if !ok {
		fmt.eprintln("usage: termctl <id|name|.> snapshot [--history <N>] [--json] [--save <file>]")
		return EXIT_USAGE
	}
	if ref == "." && id == 0 {
		fmt.eprintln("termctl: '.' requires $TERM_SESSION_ID (not inside a term session)")
		return EXIT_USAGE
	}
	c: plat_ipc.Client
	if err := rt.session_open(&c, .Cli, false); err.kind != .None do return app_fail(err)
	defer plat_ipc.client_close(&c)
	if len(resolved_ref) > 0 {
		resolved, rerr := app_session_ref(&c, resolved_ref)
		if rerr.code != EXIT_OK do return app_session_ref_fail(rerr)
		id = resolved
	}
	b: [16]u8
	w := codec.wire_writer(b[:])
	proto.enc_snapshot_req(&w, {id = id, history = history, since = -1})
	answer, code := app_agent_call_on(&c, proto.MSG_SNAPSHOT, codec.wire_bytes_written(&w))
	if code != EXIT_OK do return code
	r := codec.wire_reader(answer)
	snap := proto.dec_snapshot(&r, context.temp_allocator)
	if !codec.wr_done(&r) {
		fmt.eprintln("term: malformed snapshot from core")
		return EXIT_ERROR
	}
	if as_json || len(save) > 0 {
		data, err := json.marshal(snap, {use_enum_names = true}, context.temp_allocator)
		if err != nil do return EXIT_ERROR
		if len(save) > 0 && os.write_entire_file(save, data) != nil {
			fmt.eprintfln("term: cannot write %s", save)
			return EXIT_ERROR
		}
		if as_json do fmt.println(string(data))
		if !as_json do fmt.printfln("saved %s", save)
		return EXIT_OK
	}
	_print_snapshot(snap)
	return EXIT_OK
}

@(private = "file")
_parse_snapshot_args :: proc(ref: string, args: []string) -> (id, history: u32, resolved_ref: string, as_json: bool, save: string, ok: bool) {
	if len(ref) == 0 do return
	if ref == "." {
		if self_id, inside := app_agent_self_id(); inside do id = self_id
	} else {
		resolved_ref = ref
		if v, is_id := api.api_parse_id(ref); is_id do id = v
	}
	rest := args
	for len(rest) > 0 {
		switch rest[0] {
		case "--json":
			as_json, rest = true, rest[1:]
		case "--history":
			if len(rest) < 2 do return
			history = decimal.parse_u32(rest[1]) or_return
			rest = rest[2:]
		case "--save":
			if len(rest) < 2 do return
			save = rest[1]
			rest = rest[2:]
		case:
			return
		}
	}
	return id, history, resolved_ref, as_json, save, true
}

@(private = "file")
_print_snapshot :: proc(s: proto.Snapshot) {
	alt := " · alt screen" if s.alt_screen else ""
	fmt.printfln("session %d · %dx%d · gen %d · cursor %d,%d · %s%s", s.id, s.cols, s.rows, s.gen, s.cursor_row, s.cursor_col, s.process, alt)
	for row in s.history do _print_snap_row(row, "│ ")
	for row in s.screen do _print_snap_row(row, "")
	screen := model.screen_build(s, context.temp_allocator)
	es := model.screen_elements(&screen, context.temp_allocator)
	if len(es) > 0 do fmt.println("\nelements (refs last until the next snapshot):")
	for _, i in es do fmt.printfln("  %s", model.element_describe(es, i))
}

@(private = "file")
_print_snap_row :: proc(row: proto.Snap_Row, prefix: string) {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, prefix)
	for run in row.runs do strings.write_string(&b, run.text)
	fmt.println(strings.to_string(b))
}
