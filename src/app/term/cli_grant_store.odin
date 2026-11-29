package term

// Named grants are owner-written term.contract files. The core never reads
// them: a CLI bridge evaluates the file and narrows its own connection later.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:time"
import "core:unicode/utf8"
import program "../../features/program"
import proto "../../features/session_proto"

EXPIRES_AT_FIELD :: "expires_at = "
GRANT_USAGE :: "usage: termd grant allow <nama> [--class k:field=nilai,...] [--for d | --always] [--replace] [--session <id>... | --unlink-session <id>...]"

Grant_Entry :: struct {
	name, path:  string,
	classes:     []string,
	linked:      []string,
	expiry:      string,
	expires_at:  i64,
	err:         string,
	paired:      bool,
}

grant_dir :: proc(allocator := context.temp_allocator) -> string {
	base := os.get_env("XDG_CONFIG_HOME", allocator)
	if len(base) == 0 {
		home := os.get_env("HOME", allocator)
		if len(home) == 0 do return ""
		base = filepath.join({home, ".config"}, allocator) or_else ""
	}
	if len(base) == 0 do return ""
	return filepath.join({base, "term", "grants"}, allocator) or_else ""
}

grant_name_problem :: proc(name: string) -> string {
	if len(name) == 0 do return "a grant name cannot be empty"
	if len(name) > proto.NARROW_PRINCIPAL_MAX do return fmt.tprintf("a grant name is at most %d bytes", proto.NARROW_PRINCIPAL_MAX)
	if name == "local" do return "the name \"local\" belongs to the local transport"
	if !utf8.valid_string(name) do return "a grant name is UTF-8 text"
	for r in name {
		if r < 0x20 || r == 0x7f || (r >= 0x80 && r < 0xa0) do return "a grant name has no control characters"
		if r == '/' || r == '\\' do return "a grant name cannot contain a path separator"
	}
	if name == "." || name == ".." do return "a grant name cannot be a directory entry"
	return ""
}

grant_path :: proc(name: string, allocator := context.temp_allocator) -> (path: string, ok: bool) {
	if grant_name_problem(name) != "" do return "", false
	dir := grant_dir(allocator)
	if len(dir) == 0 do return "", false
	return filepath.join({dir, fmt.tprintf("%s.lua", name)}, allocator) or_else "", true
}

grant_write :: proc(path, source: string) -> bool {
	dir := filepath.dir(path)
	cparent := _grant_cstr(filepath.dir(dir))
	if posix.mkdir(cparent, posix.S_IRWXU) != .OK && posix.errno() != .EEXIST do return false
	cdir := _grant_cstr(dir)
	if posix.mkdir(cdir, posix.S_IRWXU) != .OK && posix.errno() != .EEXIST do return false
	if posix.chmod(cdir, posix.S_IRWXU) != .OK do return false

	tmp := fmt.tprintf("%s.tmp.%d", path, posix.getpid())
	ctmp := _grant_cstr(tmp)
	_ = posix.unlink(ctmp)
	fd := posix.open(ctmp, {.WRONLY, .CREAT, .EXCL, .NOFOLLOW, .CLOEXEC}, posix.mode_t{.IRUSR, .IWUSR})
	if fd < 0 do return false
	wrote := _grant_write_all(fd, transmute([]u8)source)
	posix.close(fd)
	if !wrote || posix.rename(ctmp, _grant_cstr(path)) != 0 {
		_ = posix.unlink(ctmp)
		return false
	}
	return true
}

grant_remove :: proc(name: string) -> int {
	path, ok := grant_path(name)
	if !ok {
		fmt.eprintfln("termd grant remove: %s", grant_name_problem(name))
		return 2
	}
	if !os.exists(path) {
		fmt.eprintfln("termd grant remove: %s: not found", name)
		return 1
	}
	if os.remove(path) != nil {
		fmt.eprintfln("termd grant remove: cannot remove %s", path)
		return 1
	}
	return 0
}

grant_list :: proc(allocator := context.temp_allocator) -> []Grant_Entry {
	out := make([dynamic]Grant_Entry, allocator)
	dir := grant_dir(allocator)
	entries, err := os.read_all_directory_by_path(dir, allocator)
	if err != nil do return out[:]
	for e in entries {
		if e.type == .Directory || !strings.has_suffix(e.name, ".lua") do continue
		name := strings.trim_suffix(e.name, ".lua")
		if grant_name_problem(name) != "" do continue
		append(&out, _grant_entry(name, e.fullpath, allocator))
	}
	slice.sort_by(out[:], proc(a, b: Grant_Entry) -> bool { return a.name < b.name })
	return out[:]
}

grant_source :: proc(specs: []string, expiry: string, deadline_ns: i64, always: bool) -> string {
	with_expiry := make([dynamic]string, context.temp_allocator)
	for spec in specs do append(&with_expiry, _grant_spec_expiry(spec, expiry))
	src := guest_allow_source(with_expiry[:])
	if always || deadline_ns == 0 do return src
	head := "return term.contract {\n"
	if !strings.has_prefix(src, head) do return src
	return fmt.tprintf("%s  %s%d,\n%s", head, EXPIRES_AT_FIELD, deadline_ns, src[len(head):])
}

grant_load :: proc(path: string, allocator := context.temp_allocator) -> (res: program.Contract_Validation_Result, expired: bool) {
	res = program.contract_load(path, allocator)
	if !res.ok do return res, false
	data, err := os.read_entire_file(path, allocator)
	if err != nil do return {err = fmt.tprintf("%s: %s", path, os.error_string(err))}, false
	deadline, found, valid := grant_deadline(string(data))
	if found && !valid do return {err = fmt.tprintf("%s: invalid expires_at", path)}, false
	if !found do return res, false
	now := time.to_unix_nanoseconds(time.now())
	if now >= deadline do return {err = fmt.tprintf("%s: contract expired", path)}, true
	_grant_set_remaining(&res.contract, time.Duration(deadline - now))
	return res, false
}

grant_deadline :: proc(source: string) -> (deadline: i64, found, valid: bool) {
	at := strings.index(source, EXPIRES_AT_FIELD)
	if at < 0 do return 0, false, true
	start := at + len(EXPIRES_AT_FIELD)
	end := start
	for end < len(source) && source[end] >= '0' && source[end] <= '9' do end += 1
	if end == start do return 0, true, false
	value, parsed := strconv.parse_i64(source[start:end])
	return value, true, parsed
}

@(private = "file")
_grant_entry :: proc(name, path: string, allocator := context.temp_allocator) -> Grant_Entry {
	data, rerr := os.read_entire_file(path, allocator)
	if rerr != nil do return {name = name, path = path, err = "unreadable"}
	deadline, found, valid := grant_deadline(string(data))
	if found && !valid do return {name = name, path = path, err = "invalid expires_at"}
	res := program.contract_eval(string(data), path, allocator)
	if !res.ok do return {name = name, path = path, err = res.err, expires_at = deadline}
	e := Grant_Entry{name = name, path = path, classes = _grant_classes(res.contract, allocator), linked = grant_linked_sessions(res.contract, allocator), expires_at = deadline, paired = pair_exists(name)}
	if !found {
		e.expiry = "always"
	} else if time.to_unix_nanoseconds(time.now()) >= deadline {
		e.expiry = "expired"
	} else {
		e.expiry = fmt.tprintf("until %d", deadline / 1_000_000_000)
	}
	return e
}

@(private = "file")
_grant_classes :: proc(c: proto.Contract, allocator := context.temp_allocator) -> []string {
	out := make([dynamic]string, allocator)
	if !c.spawn.omitted do append(&out, proto.GRANT_CLASSES[.Spawn])
	if !c.observe.omitted do append(&out, proto.GRANT_CLASSES[.Observe])
	if !c.act.omitted do append(&out, proto.GRANT_CLASSES[.Act])
	if !c.kill.omitted do append(&out, proto.GRANT_CLASSES[.Kill])
	if !c.shape.omitted do append(&out, proto.GRANT_CLASSES[.Shape])
	if !c.message.omitted do append(&out, proto.GRANT_CLASSES[.Message])
	return out[:]
}

// A loaded grant is narrowed by a bridge while it still holds the local
// transport's contract, so every expiry must be local_only like that one.
@(private = "file")
_grant_set_remaining :: proc(c: ^proto.Contract, left: time.Duration) {
	if !c.spawn.omitted {
		c.spawn.rule.expiry.duration, c.spawn.rule.expiry.local_only = left, true
	}
	if !c.observe.omitted {
		c.observe.rule.expiry.duration, c.observe.rule.expiry.local_only = left, true
	}
	if !c.act.omitted {
		c.act.rule.expiry.duration, c.act.rule.expiry.local_only = left, true
	}
	if !c.kill.omitted {
		c.kill.rule.expiry.duration, c.kill.rule.expiry.local_only = left, true
	}
	if !c.shape.omitted {
		c.shape.rule.expiry.duration, c.shape.rule.expiry.local_only = left, true
	}
	if !c.message.omitted {
		c.message.rule.expiry.duration, c.message.rule.expiry.local_only = left, true
	}
}

@(private = "file")
_grant_spec_expiry :: proc(spec, expiry: string) -> string {
	parts := strings.split(spec, ",", context.temp_allocator)
	out := make([dynamic]string, len(parts), context.temp_allocator)
	for p, i in parts {
		b: strings.Builder
		strings.builder_init(&b)
		for field in strings.split(p, ";", context.temp_allocator) {
			if strings.has_prefix(strings.trim_space(field), "expiry=") do continue
			if len(strings.to_string(b)) > 0 do strings.write_byte(&b, ';')
			strings.write_string(&b, strings.trim_space(field))
		}
		fmt.sbprintf(&b, ";expiry=%s", expiry)
		out[i] = strings.to_string(b)
	}
	return strings.join(out[:], ",", context.temp_allocator)
}

@(private = "file")
_grant_write_all :: proc(fd: posix.FD, data: []u8) -> bool {
	off := 0
	for off < len(data) {
		n := posix.write(fd, raw_data(data[off:]), uint(len(data)) - uint(off))
		if n > 0 {
			off += int(n)
			continue
		}
		if n < 0 && posix.errno() == .EINTR do continue
		return false
	}
	return true
}

@(private = "file")
_grant_cstr :: proc(s: string) -> cstring { return fmt.ctprintf("%s", s) }
