package cli

// `termctl signal <id|name> <INT|SIGINT|2|…>` and
// `termctl resize <id|name> <COLSxROWS>`.
// A signal goes where ^C goes (the foreground job). A resize applies only
// while no window shows the session: a window leads its size.

import "core:fmt"
import "core:reflect"
import "core:strings"
import "core:sys/posix"
import decimal "../../../packages/decimal"
import api "../../features/session_api"
import plat_ipc "../../../packages/ipc"

app_cli_agent_signal :: proc(id: u32, args: []string) -> int {
	sig, ok := app_cli_parse_signal(args[0] if len(args) == 1 else "")
	if !ok {
		fmt.eprintln("unknown signal")
		return EXIT_ERROR
	}
	c: plat_ipc.Client
	if err := api.api_open(&c, false); err.kind != .None {
		return app_fail(err)
	}
	defer plat_ipc.client_close(&c)
	return app_fail(api.api_signal(&c, id, sig))
}

app_cli_agent_resize :: proc(id: u32, args: []string) -> int {
	size, ok := app_cli_parse_size(args[0] if len(args) == 1 else "")
	if !ok {
		fmt.eprintln("size is COLSxROWS within 2x1..1000x500")
		return EXIT_ERROR
	}
	c: plat_ipc.Client
	if err := api.api_open(&c, false); err.kind != .None {
		return app_fail(err)
	}
	defer plat_ipc.client_close(&c)
	return app_fail(api.api_resize(&c, id, size))
}

// app_cli_parse_signal accepts a number (1..64) or a name with or without
// SIG, any case (INT, sigterm, SIGUSR1).
app_cli_parse_signal :: proc(s: string) -> (sig: i32, ok: bool) {
	if n, is_num := decimal.parse_u32(s); is_num {
		return i32(n), n >= 1 && n <= 64
	}
	if len(s) == 0 do return 0, false
	name := strings.to_upper(s, context.temp_allocator)
	if !strings.has_prefix(name, "SIG") {
		name = strings.concatenate({"SIG", name}, context.temp_allocator)
	}
	v := reflect.enum_from_name(posix.Signal, name) or_return
	return i32(v), i32(v) > 0
}
