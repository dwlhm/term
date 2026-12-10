package cli

// `termctl ls [--json | --output text|json]`: synchronous LIST to session core.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import api "../../features/session_api"
import proto "../../features/session_proto"
import plat_ipc "../../../packages/ipc"

@(private = "package")
CLI_COLUMNS :: 12

@(private = "file")
CLI_MSG_MAX :: 48

// New columns go at the end: a script that reads an older column position
// keeps working (SIZE stays the 6th cell).
@(private = "file")
LS_HEADER :: [CLI_COLUMNS]string{"ID", "STATE", "PID", "PROCESS", "CWD", "SIZE", "HELD-BY", "QUEUE", "TITLE", "NAME", "APP", "MSG"}

Finish_Json :: struct {
	seq:       u32,
	exit_code: Maybe(i32),
	status:    string,
}

Ls_Json_Row :: struct {
	id:        u32,
	name:      string,
	state:     string,
	source:    string,
	suspect:   bool,
	finish:    Maybe(Finish_Json),
	exit_code: i32,
	pid:       u32,
	process:   string,
	command:   string,
	cwd:       string,
	cols:      u16,
	rows:      u16,
	attached:  bool,
	held_by:       string,
	queue_pending: u32,
	queue_claimed: u32,
	title:         string,
	app:           string,
	kind:          string,
	msg:           string,
}

cli_finish_json :: proc(seq: u32, status: proto.Finish_Status, has_code: bool, code: i32) -> Maybe(Finish_Json) {
	if seq == 0 || status == .None do return nil
	return Finish_Json{
		seq       = seq,
		exit_code = code if has_code else nil,
		status    = proto.finish_status_name(status),
	}
}

app_cli_session_ls :: proc(args: []string) -> int {
	as_json, ok := _ls_parse_args(args)
	if !ok do return EXIT_ERROR

	c: plat_ipc.Client
	if err := api.api_open(&c, false); err.kind == .No_Server {
		if as_json do fmt.println("[]")
		else do _print_empty_header()
		return EXIT_OK
	} else if err.kind != .None {
		return app_fail(err)
	}
	defer plat_ipc.client_close(&c)

	rows, err := api.api_ls(&c, context.temp_allocator)
	if err.kind != .None do return app_fail(err)

	if as_json do _cli_print_json(rows)
	else do _cli_print_sessions(rows)
	return EXIT_OK
}

@(private = "file")
_ls_parse_args :: proc(args: []string) -> (as_json: bool, ok: bool) {
	for i := 0; i < len(args); i += 1 {
		arg := args[i]
		switch arg {
		case "--json":
			as_json = true
		case "--output":
			if i + 1 >= len(args) {
				fmt.eprintln("--output is text or json")
				return false, false
			}
			val := args[i + 1]
			i += 1
			switch val {
			case "json": as_json = true
			case "text": as_json = false
			case:
				fmt.eprintln("--output is text or json")
				return false, false
			}
		case:
			fmt.eprintfln("unknown option: %s", arg)
			return false, false
		}
	}
	return as_json, true
}

@(private = "file")
_print_empty_header :: proc() {
	header := LS_HEADER
	b := strings.builder_make(context.temp_allocator)
	for h, i in header {
		strings.write_string(&b, h)
		if i < CLI_COLUMNS - 1 do strings.write_string(&b, "  ")
	}
	fmt.println(strings.to_string(b))
}

@(private = "file")
_cli_print_json :: proc(rows: []proto.Session_Row) {
	json_rows := make([dynamic]Ls_Json_Row, context.temp_allocator)
	for row in rows {
		append(&json_rows, Ls_Json_Row{
			id        = row.id,
			name      = row.name,
			state     = proto.session_state_name(row.state),
			source    = proto.state_source_name(row.source),
			suspect   = row.suspect,
			finish    = cli_finish_json(row.finish_seq, row.finish_status, row.has_finish_code, row.finish_code),
			exit_code = row.exit_code,
			pid       = row.pid,
			process   = row.process,
			command   = row.command,
			cwd       = row.cwd,
			cols      = row.cols,
			rows      = row.rows,
			attached  = row.attached,
			held_by       = row.controller,
			queue_pending = row.queue_pending,
			queue_claimed = row.queue_claimed,
			title         = row.title,
			app           = row.app,
			kind          = row.kind,
			msg           = row.status,
		})
	}
	bytes, err := json.marshal(json_rows[:], {pretty = false}, context.temp_allocator)
	if err == nil do fmt.println(string(bytes))
	else do fmt.println("[]")
}

@(private = "file")
_cli_print_sessions :: proc(rows: []proto.Session_Row) {
	table := make([dynamic][CLI_COLUMNS]string, context.temp_allocator)
	append(&table, LS_HEADER)
	for row in rows {
		append(&table, _cli_cells(row))
	}
	widths: [CLI_COLUMNS]int
	for cells in table {
		for cell, c in cells do widths[c] = max(widths[c], len(cell))
	}
	for cells in table {
		b := strings.builder_make(context.temp_allocator)
		for cell, c in cells {
			strings.write_string(&b, cell)
			if c < CLI_COLUMNS - 1 {
				for _ in 0..<widths[c] - len(cell) + 2 do strings.write_byte(&b, ' ')
			}
		}
		fmt.println(strings.to_string(b))
	}
}

@(private = "package")
_cli_cells :: proc(r: proto.Session_Row) -> [CLI_COLUMNS]string {
	state_str := proto.session_state_name(r.state)
	if r.state == .Exit do state_str = fmt.tprintf("exit %d", r.exit_code)
	if r.state == .Blocked && len(r.kind) > 0 do state_str = fmt.tprintf("blocked (%s)", r.kind)
	size_str := "-"
	if r.cols > 0 && r.rows > 0 {
		size_str = fmt.tprintf("%dx%d", r.cols, r.rows)
	}
	held_str := r.controller if len(r.controller) > 0 else "-"
	return {
		fmt.tprintf("%d", r.id),
		state_str,
		fmt.tprintf("%d", r.pid),
		_cli_clean(r.process),
		_cli_home_relative(_cli_clean(r.cwd)),
		size_str,
		_cli_clean(held_str),
		_requests_cell(r),
		_cli_clean(r.title),
		_cli_clean(r.name) if len(r.name) > 0 else "-",
		_cli_clean(r.app) if len(r.app) > 0 else "-",
		_cli_short_msg(r.status),
	}
}

// _requests_cell: "2 pending, 1 claimed", "-" when empty.
@(private = "file")
_requests_cell :: proc(r: proto.Session_Row) -> string {
	switch {
	case r.queue_pending > 0 && r.queue_claimed > 0: return fmt.tprintf("%d pending, %d claimed", r.queue_pending, r.queue_claimed)
	case r.queue_pending > 0:                        return fmt.tprintf("%d pending", r.queue_pending)
	case r.queue_claimed > 0:                        return fmt.tprintf("%d claimed", r.queue_claimed)
	}
	return "-"
}

@(private = "file")
_cli_short_msg :: proc(s: string) -> string {
	clean := _cli_clean(s)
	if len(clean) == 0 do return "-"
	if len(clean) <= CLI_MSG_MAX do return clean
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, clean[:CLI_MSG_MAX])
	strings.write_string(&b, "…")
	return strings.to_string(b)
}

_cli_clean :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for ch in s {
		if ch == '\n' || ch == '\r' || ch == '\t' {
			strings.write_byte(&b, ' ')
		} else if ch >= ' ' && ch != 0x7f {
			strings.write_rune(&b, ch)
		}
	}
	return strings.to_string(b)
}

@(private = "file")
_cli_home_relative :: proc(cwd: string) -> string {
	home := os.get_env("HOME", context.temp_allocator)
	if len(home) == 0 || !strings.has_prefix(cwd, home) do return cwd
	rest := cwd[len(home):]
	if len(rest) == 0 do return "~"
	return fmt.tprintf("~%s", rest) if rest[0] == '/' else cwd
}
