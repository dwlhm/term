package feature_session_core

// Audit logging (G-L9): every deny, narrow, revoke, kick, detach event is
// appended to audit.jsonl in the log tier directory as a single JSON line.
// Rotates to audit.jsonl.1 at 1 MiB limit. File mode 0600.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"
import proto "../session_proto"
import ipc "../../platform/ipc"

AUDIT_MAX_BYTES :: 1024 * 1024

core_audit :: proc(c: ^Core, entry: proto.Audit_Entry) {
	buf: [512]u8
	path := proto.log_path(buf[:], proto.AUDIT_LOG)
	if path == "/dev/null" || len(path) == 0 do return

	e := entry
	if e.ts == 0 {
		e.ts = time.to_unix_nanoseconds(time.now()) / 1_000_000
	}

	line := _format_audit_line(e, context.temp_allocator)
	_write_audit_line(path, line)
}

@(private = "file")
_format_audit_line :: proc(e: proto.Audit_Entry, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, "{\"ts\":")
	strings.write_i64(&b, e.ts)
	strings.write_string(&b, ",\"event\":")
	_write_json_str(&b, e.event)
	strings.write_string(&b, ",\"client\":")
	strings.write_u64(&b, u64(e.client))
	strings.write_string(&b, ",\"principal\":")
	_write_json_str(&b, e.principal)
	strings.write_string(&b, ",\"kind\":")
	strings.write_u64(&b, u64(e.kind))
	_write_audit_extras(&b, e)
	strings.write_string(&b, "}\n")
	return strings.to_string(b)
}

@(private = "file")
_write_audit_extras :: proc(b: ^strings.Builder, e: proto.Audit_Entry) {
	if len(e.class) > 0 {
		strings.write_string(b, ",\"class\":")
		_write_json_str(b, e.class)
	}
	if e.session > 0 {
		strings.write_string(b, ",\"session\":")
		strings.write_u64(b, u64(e.session))
	}
	if e.target > 0 {
		strings.write_string(b, ",\"target\":")
		strings.write_u64(b, u64(e.target))
	}
	if e.pid > 0 {
		strings.write_string(b, ",\"pid\":")
		strings.write_i64(b, i64(e.pid))
	}
	if len(e.reason) > 0 {
		strings.write_string(b, ",\"reason\":")
		_write_json_str(b, e.reason)
	}
	if len(e.auth) > 0 {
		strings.write_string(b, ",\"auth\":")
		_write_json_str(b, e.auth)
	}
	if len(e.name) > 0 {
		strings.write_string(b, ",\"name\":")
		_write_json_str(b, e.name)
	}
	if e.event == "pair" {
		strings.write_string(b, ",\"ok\":")
		strings.write_string(b, "true" if e.ok else "false")
	}
	if e.event == "narrow" {
		strings.write_string(b, ",\"remote\":")
		strings.write_string(b, "true" if e.remote else "false")
	}
}

@(private = "file")
_write_json_str :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for i := 0; i < len(s); i += 1 {
		ch := s[i]
		switch ch {
		case '"':  strings.write_string(b, "\\\"")
		case '\\': strings.write_string(b, "\\\\")
		case '\b': strings.write_string(b, "\\b")
		case 12:   strings.write_string(b, "\\f")
		case '\n': strings.write_string(b, "\\n")
		case '\r': strings.write_string(b, "\\r")
		case '\t': strings.write_string(b, "\\t")
		case:
			if ch < 0x20 {
				fmt.sbprintf(b, "\\u%04X", ch)
			} else {
				strings.write_byte(b, ch)
			}
		}
	}
	strings.write_byte(b, '"')
}

@(private = "file")
_last_audit_err: bool

@(private = "file")
_write_audit_line :: proc(path: string, line: string) {
	cpath := strings.clone_to_cstring(path, context.temp_allocator)

	// Check rotation if file exists
	st: posix.stat_t
	if posix.stat(cpath, &st) == .OK {
		if st.st_size >= AUDIT_MAX_BYTES {
			_rotate_audit(path)
		}
	}

	fd := posix.open(cpath, {.WRONLY, .CREAT, .APPEND}, posix.mode_t{.IRUSR, .IWUSR})
	if fd == -1 {
		if !_last_audit_err {
			_last_audit_err = true
			fmt.eprintfln("core_audit: failed to open %s", path)
		}
		return
	}
	defer posix.close(fd)

	rem := len(line)
	ptr := raw_data(transmute([]u8)line)
	for rem > 0 {
		n := posix.write(fd, ptr, uint(rem))
		if n <= 0 {
			if !_last_audit_err {
				_last_audit_err = true
				fmt.eprintfln("core_audit: failed to write to %s", path)
			}
			return
		}
		rem -= n
		ptr = ([^]u8)(uintptr(ptr) + uintptr(n))
	}
	_last_audit_err = false
}

@(private = "file")
_rotate_audit :: proc(path: string) {
	buf: [512]u8
	p1 := proto.log_path(buf[:], proto.AUDIT_LOG_OLD)
	if p1 == "/dev/null" || len(p1) == 0 do return
	c0 := strings.clone_to_cstring(path, context.temp_allocator)
	c1 := strings.clone_to_cstring(p1, context.temp_allocator)
	posix.rename(c0, c1)
}
