package cli

// Named grants are owner-written term.define contract files stored in
// $XDG_CONFIG_HOME/term/grants/<name>.lua (dir 0700, file 0600, atomic write).
// The core never reads them: bridge-stream evaluates the file and narrows its
// own connection.

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sys/posix"
import "core:time"
import "core:unicode/utf8"
import program "../../features/program"
import rt "../../features/session_runtime"
import proto "../../../packages/session_wire"
import plat_ipc "../../../packages/ipc"

Grant_Entry :: struct {
	name, path: string,
	classes:    []string,
	linked:     []string,
	expiry:     string,
	expires_at: i64,
	err:        string,
}

grant_dir :: proc(allocator := context.temp_allocator) -> string {
	base := os.get_env("XDG_CONFIG_HOME", allocator)
	if len(base) == 0 {
		home := os.get_env("HOME", allocator)
		if len(home) == 0 do return ""
		base = filepath.join({home, ".config"}, allocator) or_else ""
	}
	if len(base) == 0 do return ""
	return filepath.join({base, rt.APP_NAME, "grants"}, allocator) or_else ""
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
	term_dir := filepath.dir(dir)
	_ = os.make_directory_all(filepath.dir(term_dir))
	cparent := _grant_cstr(term_dir)
	if posix.mkdir(cparent, posix.S_IRWXU) != .OK && posix.errno() != .EEXIST do return false
	cdir := _grant_cstr(dir)
	if posix.mkdir(cdir, posix.S_IRWXU) != .OK && posix.errno() != .EEXIST do return false
	if _grant_check_dir_safe(dir) != "" do return false

	// Refuse to overwrite a symlink at target path.
	cpath := _grant_cstr(path)
	st: posix.stat_t
	if posix.lstat(cpath, &st) == .OK {
		if posix.S_ISLNK(st.st_mode) || !posix.S_ISREG(st.st_mode) do return false
		if st.st_uid != posix.geteuid() do return false
	}

	tmp := fmt.tprintf("%s.tmp.%d", path, posix.getpid())
	ctmp := _grant_cstr(tmp)
	_ = posix.unlink(ctmp)
	fd := posix.open(ctmp, {.WRONLY, .CREAT, .EXCL, .CLOEXEC} | plat_ipc.open_nofollow(), posix.mode_t{.IRUSR, .IWUSR})
	if fd < 0 do return false
	wrote := _grant_write_all(fd, transmute([]u8)source)
	if wrote do _ = posix.fsync(fd)
	posix.close(fd)
	if !wrote || posix.rename(ctmp, cpath) != 0 {
		_ = posix.unlink(ctmp)
		return false
	}
	return true
}

grant_list :: proc(allocator := context.temp_allocator) -> []Grant_Entry {
	out := make([dynamic]Grant_Entry, allocator)
	dir := grant_dir(allocator)
	if len(dir) == 0 || !os.exists(dir) do return out[:]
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

// grant_load loads a stored grant file from $XDG_CONFIG_HOME/term/grants/ with
// strict security checks (no symlinks, owner UID only, no group/other perms).
grant_load :: proc(path: string, allocator := context.temp_allocator) -> (res: program.Contract_Validation_Result, expired: bool) {
	if problem := _grant_check_file_safe(path); problem != "" {
		return {err = problem}, false
	}
	return grant_load_input(path, allocator)
}

// grant_load_input validates a term.define file and enforces its expires_at
// deadline (if present), without requiring 0600 on user source files outside
// the grants store.
grant_load_input :: proc(path: string, allocator := context.temp_allocator) -> (res: program.Contract_Validation_Result, expired: bool) {
	res = program.contract_load(path, allocator)
	if !res.ok do return res, false
	if !res.has_expires_at do return res, false
	now := time.to_unix_nanoseconds(time.now())
	if now >= res.expires_at do return {err = fmt.tprintf("%s: contract expired", path)}, true
	_grant_set_remaining(&res.contract, time.Duration(res.expires_at - now))
	return res, false
}

grant_contract_has_any :: proc(c: proto.Contract) -> bool {
	return !c.spawn.omitted || !c.observe.omitted || !c.act.omitted || !c.kill.omitted || !c.shape.omitted
}

grant_contract_max_duration :: proc(c: proto.Contract) -> time.Duration {
	best: time.Duration = 0
	if !c.spawn.omitted && c.spawn.rule.expiry.duration > best do best = c.spawn.rule.expiry.duration
	if !c.observe.omitted && c.observe.rule.expiry.duration > best do best = c.observe.rule.expiry.duration
	if !c.act.omitted && c.act.rule.expiry.duration > best do best = c.act.rule.expiry.duration
	if !c.kill.omitted && c.kill.rule.expiry.duration > best do best = c.kill.rule.expiry.duration
	if !c.shape.omitted && c.shape.rule.expiry.duration > best do best = c.shape.rule.expiry.duration
	return best
}

// grant_canonical_source serializes a validated grant contract into a clean,
// pure-declarative term.define Lua file (name, optional expires_at, allow only).
grant_canonical_source :: proc(name: string, c: proto.Contract, deadline_ns: i64, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, "return term.define {\n")
	if len(name) > 0 do fmt.sbprintf(&b, "  name = %s,\n", _lua_quote(name))
	if deadline_ns > 0 do fmt.sbprintf(&b, "  expires_at = %d,\n", deadline_ns)
	strings.write_string(&b, "  allow = {\n")
	if !c.spawn.omitted {
		exp := proto.format_expiry(c.spawn.rule.expiry, context.temp_allocator)
		fmt.sbprintf(&b, "    spawn = {{ max = %d, expiry = %s }},\n", c.spawn.rule.max.limit, _lua_quote(exp))
	}
	_write_sess_class(&b, "observe", c.observe)
	_write_sess_class(&b, "act", c.act)
	_write_sess_class(&b, "kill", c.kill)
	_write_sess_class(&b, "shape", c.shape)
	strings.write_string(&b, "  },\n}\n")
	return strings.to_string(b)
}

@(private = "file")
_write_sess_class :: proc(b: ^strings.Builder, name: string, entry: proto.Entry(proto.Sess_Rule)) {
	if entry.omitted do return
	fmt.sbprintf(b, "    %s = {{ sessions = ", name)
	_write_sessions_lua(b, entry.rule.sessions)
	exp := proto.format_expiry(entry.rule.expiry, context.temp_allocator)
	fmt.sbprintf(b, ", expiry = %s }},\n", _lua_quote(exp))
}

@(private = "file")
_write_sessions_lua :: proc(b: ^strings.Builder, sf: proto.Sessions_Field) {
	if sf.any {
		strings.write_string(b, `"any"`)
		return
	}
	if sf.own && len(sf.targets) == 0 && len(sf.owned_targets) == 0 {
		strings.write_string(b, `"own"`)
		return
	}
	parts := make([dynamic]string, context.temp_allocator)
	if sf.own do append(&parts, "own = true")
	for t in sf.targets {
		append(&parts, fmt.tprintf("%d", t.id) if t.id > 0 else _lua_quote(t.name))
	}
	if len(sf.owned_targets) > 0 {
		ob := strings.builder_make(context.temp_allocator)
		strings.write_string(&ob, "owned = { ")
		for t, i in sf.owned_targets {
			if i > 0 do strings.write_string(&ob, ", ")
			if t.id > 0 do fmt.sbprintf(&ob, "%d", t.id)
			else do strings.write_string(&ob, _lua_quote(t.name))
		}
		strings.write_string(&ob, " }")
		append(&parts, strings.to_string(ob))
	}
	strings.write_string(b, "{ ")
	strings.write_string(b, strings.join(parts[:], ", ", context.temp_allocator))
	strings.write_string(b, " }")
}

@(private = "file")
_grant_entry :: proc(name, path: string, allocator := context.temp_allocator) -> Grant_Entry {
	if problem := _grant_check_file_safe(path); problem != "" {
		return {name = name, path = path, err = problem}
	}
	res := program.contract_load(path, allocator)
	if !res.ok do return {name = name, path = path, err = res.err}
	e := Grant_Entry{
		name       = name,
		path       = path,
		classes    = _grant_classes(res.contract, allocator),
		linked     = _grant_linked_sessions(res.contract, allocator),
		expires_at = res.expires_at if res.has_expires_at else 0,
	}
	if !res.has_expires_at {
		e.expiry = "always"
	} else if time.to_unix_nanoseconds(time.now()) >= res.expires_at {
		e.expiry = "expired"
	} else {
		e.expiry = _grant_expiry_text(res.expires_at)
	}
	return e
}

@(private = "file")
_grant_check_dir_safe :: proc(dir: string) -> string {
	st: posix.stat_t
	if posix.lstat(_grant_cstr(dir), &st) != .OK {
		return fmt.tprintf("%s: cannot stat grant directory", dir)
	}
	if posix.S_ISLNK(st.st_mode) {
		return fmt.tprintf("%s: grant directory must not be a symlink", dir)
	}
	if !posix.S_ISDIR(st.st_mode) {
		return fmt.tprintf("%s: grant path is not a directory", dir)
	}
	if st.st_uid != posix.geteuid() {
		return fmt.tprintf("%s: grant directory is not owned by current user", dir)
	}
	if _grant_mode_bits(st) & 0o077 != 0 {
		return fmt.tprintf("%s: grant directory permissions are too open (expected 0700)", dir)
	}
	return ""
}

@(private = "file")
_grant_check_file_safe :: proc(path: string) -> string {
	if derr := _grant_check_dir_safe(filepath.dir(path)); derr != "" do return derr
	st: posix.stat_t
	if posix.lstat(_grant_cstr(path), &st) != .OK {
		return fmt.tprintf("%s: cannot stat grant file", path)
	}
	if posix.S_ISLNK(st.st_mode) {
		return fmt.tprintf("%s: grant file must not be a symlink", path)
	}
	if !posix.S_ISREG(st.st_mode) {
		return fmt.tprintf("%s: grant file must be a regular file", path)
	}
	if st.st_uid != posix.geteuid() {
		return fmt.tprintf("%s: grant file is not owned by current user", path)
	}
	if _grant_mode_bits(st) & 0o077 != 0 {
		return fmt.tprintf("%s: grant file permissions are too open (expected 0600)", path)
	}
	return ""
}

@(private = "file")
_grant_mode_bits :: proc(st: posix.stat_t) -> int {
	return int(transmute(intrinsics.type_bit_set_underlying_type(posix.mode_t))st.st_mode) & 0o777
}

@(private = "file")
_grant_classes :: proc(c: proto.Contract, allocator := context.temp_allocator) -> []string {
	out := make([dynamic]string, allocator)
	if !c.spawn.omitted do append(&out, proto.GRANT_CLASSES[.Spawn])
	if !c.observe.omitted do append(&out, proto.GRANT_CLASSES[.Observe])
	if !c.act.omitted do append(&out, proto.GRANT_CLASSES[.Act])
	if !c.kill.omitted do append(&out, proto.GRANT_CLASSES[.Kill])
	if !c.shape.omitted do append(&out, proto.GRANT_CLASSES[.Shape])
	return out[:]
}

@(private = "file")
_grant_linked_sessions :: proc(c: proto.Contract, allocator := context.temp_allocator) -> []string {
	ids := make([dynamic]u32, context.temp_allocator)
	entries := [?]proto.Entry(proto.Sess_Rule){c.observe, c.act, c.kill, c.shape}
	for entry in entries {
		if entry.omitted do continue
		for t in entry.rule.sessions.targets {
			if t.id == 0 do continue
			seen := false
			for existing in ids do if existing == t.id { seen = true; break }
			if !seen do append(&ids, t.id)
		}
	}
	slice.sort(ids[:])
	out := make([]string, len(ids), allocator)
	for id, i in ids do out[i] = strings.clone(fmt.tprintf("%d", id), allocator)
	return out
}

// The deadline of a loaded grant is absolute: no class outlives it, and a
// shorter relative duration of its own is kept.
@(private = "file")
_grant_set_remaining :: proc(c: ^proto.Contract, left: time.Duration) {
	_grant_cap(c.spawn.omitted, &c.spawn.rule.expiry, left)
	_grant_cap(c.observe.omitted, &c.observe.rule.expiry, left)
	_grant_cap(c.act.omitted, &c.act.rule.expiry, left)
	_grant_cap(c.kill.omitted, &c.kill.rule.expiry, left)
	_grant_cap(c.shape.omitted, &c.shape.rule.expiry, left)
}

@(private = "file")
_grant_cap :: proc(omitted: bool, e: ^proto.Expiry_Field, left: time.Duration) {
	if omitted do return
	if e.duration == 0 || e.duration > left do e.duration = left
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

// Lua string literals understand \ddd, but fmt's %q does not emit them.
@(private)
_lua_quote :: proc(s: string) -> string {
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	strings.write_byte(&b, '"')
	for i := 0; i < len(s); i += 1 {
		c := s[i]
		switch c {
		case '\\': strings.write_string(&b, "\\\\")
		case '"':  strings.write_string(&b, "\\\"")
		case '\n': strings.write_string(&b, "\\n")
		case '\r': strings.write_string(&b, "\\r")
		case '\t': strings.write_string(&b, "\\t")
		case:
			if c < 0x20 do fmt.sbprintf(&b, "\\%d", c)
			else do strings.write_byte(&b, c)
		}
	}
	strings.write_byte(&b, '"')
	return strings.to_string(b)
}
