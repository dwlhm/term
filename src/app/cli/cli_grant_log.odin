package cli

// `termd grant log [--json] [-n N]`: read the grant audit log directly from
// audit.jsonl in the shared log tier directory. Works even if the core is down.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"
import decimal "../../../packages/decimal"
import proto "../../features/session_proto"

GRANT_LOG_USAGE :: "usage: termd grant log [--json] [-n N]"
GRANT_LOG_HEAD  :: "TIME (UTC)          EVENT   CLIENT     PRINCIPAL    CLASS/SESS REASON"

@(private)
Grant_Log_Opts :: struct {
	json:  bool,
	limit: int,
	help:  bool,
}

@(private)
_client_grant_log :: proc(args: []string) -> int {
	opts, ok := _grant_log_opts(args)
	if !ok do return EXIT_USAGE
	if opts.help {
		fmt.printfln("%s\n\nShow grant audit log entries (default last 50).", GRANT_LOG_USAGE)
		return EXIT_OK
	}
	lines, code := _audit_lines(opts.limit)
	if code != EXIT_OK do return code
	if len(lines) == 0 {
		fmt.println("no audit entries")
		return EXIT_OK
	}
	if !opts.json do fmt.println(GRANT_LOG_HEAD)
	for line in lines do fmt.println(line if opts.json else _audit_row(line))
	return EXIT_OK
}

@(private)
_grant_log_opts :: proc(args: []string) -> (o: Grant_Log_Opts, ok: bool) {
	o.limit = 50
	for i := 0; i < len(args); i += 1 {
		switch args[i] {
		case "-h", "--help", "help": o.help = true
		case "--json":               o.json = true
		case "-n":
			v, v_ok := 0, false
			if i + 1 < len(args) do v, v_ok = decimal.parse_int(args[i + 1])
			if !v_ok || v <= 0 {
				fmt.eprintln("termd grant log: -n takes a positive integer")
				return o, false
			}
			o.limit = v
			i += 1
		case:
			fmt.eprintfln("termd grant log: unknown argument %q\n%s", args[i], GRANT_LOG_USAGE)
			return o, false
		}
	}
	return o, true
}

// _audit_lines: the last limit non-empty lines of the audit log; code 1 = unreadable.
@(private)
_audit_lines :: proc(limit: int) -> (lines: []string, code: int) {
	buf: [512]u8
	path := proto.log_path(buf[:], proto.AUDIT_LOG)
	if posix.access(strings.clone_to_cstring(path, context.temp_allocator), {}) != .OK do return nil, EXIT_OK
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		fmt.eprintfln("termd grant log: cannot read %s", path)
		return nil, EXIT_ERROR
	}
	return _audit_tail(string(data), limit), EXIT_OK
}

@(private)
_audit_tail :: proc(text: string, limit: int) -> []string {
	kept := make([dynamic]string, 0, 64, context.temp_allocator)
	for line in strings.split_lines(text, context.temp_allocator) {
		if trimmed := strings.trim_space(line); len(trimmed) > 0 do append(&kept, trimmed)
	}
	return kept[max(0, len(kept) - limit):]
}

// _audit_row formats one JSON line as a table row; a line that is not an
// Audit_Entry is shown as it is.
@(private)
_audit_row :: proc(line: string) -> string {
	e: proto.Audit_Entry
	if json.unmarshal(transmute([]u8)line, &e, .JSON, context.temp_allocator) != nil do return line
	t := time.unix(e.ts / 1000, (e.ts % 1000) * 1_000_000)
	y, m, d := time.date(t)
	hh, mm, ss := time.clock(t)
	ts := fmt.tprintf("%04d-%02d-%02d %02d:%02d:%02d", y, int(m), d, hh, mm, ss)
	return fmt.tprintf("%-19s %-7s %-10d %-12s %-10s %s", ts, e.event, e.client, e.principal, _audit_scope(e), e.reason)
}

@(private = "file")
_audit_scope :: proc(e: proto.Audit_Entry) -> string {
	switch {
	case e.class != "" && e.session > 0: return fmt.tprintf("%s/%d", e.class, e.session)
	case e.class != "":                  return e.class
	case e.session > 0:                  return fmt.tprintf("sess %d", e.session)
	case e.target > 0:                   return fmt.tprintf("tgt %d", e.target)
	}
	return ""
}
