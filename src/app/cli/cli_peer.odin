package cli

// `termctl peer <id | add | revoke | rm | ls>`:
// Manages pinned peer keys ($XDG_CONFIG_HOME/term/bridge/peers/<name>.pub, 0600),
// peer grants ($XDG_CONFIG_HOME/term/grants/<name>.lua, 0600), live bridge
// control sockets ($TERM_SESSION_DIR/peers/<name>.ctl), and node identity
// delegated to the internal `term-bridge` helper (docs/PEER_SPEC.md).

import "base:intrinsics"
import "core:c"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sys/posix"
import "core:time"
import api "../../features/session_api"
import program "../../features/program"
import osauth "../../platform/osauth"
import proto "../../../packages/session_wire"
import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"

TERMCTL_PEER_USAGE :: "usage: termctl peer <id [--json] | add <file.lua> [--replace] | add <name> <x25519:key> [--replace] | revoke <name> | rm <name> | ls [--json]>"
PEER_ADD_USAGE     :: "usage: termctl peer add <file.lua> [--replace] | peer add <name> <x25519:key> [--replace]"
PEER_HELPER_NAME   :: rt.BRIDGE_HELPER
PEER_CTL_SUFFIX    :: ".ctl"
PEER_CTL_TIMEOUT   :: 500 // ms for status query
PEER_UNLINK_WAIT   :: 5 * time.Second

Peer_Ls_Row :: struct {
	name:   string `json:"name"`,
	key:    string `json:"key"`,
	bridge: string `json:"bridge"`,
	grant:  string `json:"grant"`,
	error:  string `json:"error,omitempty"`,
}

// app_cli_peer dispatches the 5 `termctl peer` verbs.
app_cli_peer :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.eprintln(TERMCTL_PEER_USAGE)
		return EXIT_USAGE
	}
	switch args[0] {
	case "-h", "--help", "help": return app_cli_termctl_help({"peer"})
	case "id":                   return app_cli_peer_id(args[1:])
	case "add":                  return app_cli_peer_add(args[1:])
	case "revoke":               return app_cli_peer_revoke(args[1:])
	case "rm":                   return app_cli_peer_rm(args[1:])
	case "ls":                   return app_cli_peer_ls(args[1:])
	}
	fmt.eprintfln("termctl peer: unknown verb %q\n%s", args[0], TERMCTL_PEER_USAGE)
	return EXIT_USAGE
}

// ---- peer id ----

app_cli_peer_id :: proc(args: []string) -> int {
	buf: [1024]u8
	return app_cli_peer_id_with_helper(args, rt.helper_exe(buf[:], PEER_HELPER_NAME))
}

app_cli_peer_id_with_helper :: proc(args: []string, helper: string) -> int {
	if len(args) > 0 && is_help(args[0]) {
		fmt.println("usage: termctl peer id [--json]\n\nPrint this node's X25519 public key and fingerprint (creates identity.key 0600 on first use).")
		return EXIT_OK
	}
	as_json, ok := _parse_json_flag(args, "usage: termctl peer id [--json]")
	if !ok do return EXIT_USAGE
	if helper == "" {
		fmt.eprintfln("termctl peer id: internal helper '%s' not found", PEER_HELPER_NAME)
		return EXIT_ERROR
	}
	cmd := []string{helper, "id", "--json"} if as_json else []string{helper, "id"}
	return _peer_exec_passthrough(cmd)
}

// ---- peer add ----

app_cli_peer_add :: proc(args: []string) -> int {
	buf: [1024]u8
	return app_cli_peer_add_with_auth(args, _peer_os_auth, nil, rt.helper_exe(buf[:], PEER_HELPER_NAME))
}

app_cli_peer_add_with_auth :: proc(args: []string, ask: Grant_Auth, data: rawptr, helper := "") -> int {
	pos := make([dynamic]string, context.temp_allocator)
	replace := false
	for a in args {
		switch {
		case is_help(a):
			fmt.println(PEER_ADD_USAGE)
			fmt.println("\n  Register a peer from a term.define{…} Lua file (with optional allow block)")
			fmt.println("  or pin a peer's x25519 public key directly (default-deny, no OS auth).")
			fmt.println("\n  --replace   replace an existing pinned peer")
			return EXIT_OK
		case a == "--replace":
			replace = true
		case strings.has_prefix(a, "-"):
			fmt.eprintfln("termctl peer add: unknown option %q\n%s", a, PEER_ADD_USAGE)
			return EXIT_USAGE
		case:
			append(&pos, a)
		}
	}

	switch len(pos) {
	case 1:
		return _peer_add_file(pos[0], replace, ask, data, helper)
	case 2:
		return _peer_add_shortcut(pos[0], pos[1], replace, helper)
	}
	fmt.eprintln(PEER_ADD_USAGE)
	return EXIT_USAGE
}

@(private = "file")
_peer_add_shortcut :: proc(name, key: string, replace: bool, helper: string) -> int {
	if problem := grant_name_problem(name); problem != "" {
		fmt.eprintfln("termctl peer add: %s", problem)
		return EXIT_USAGE
	}
	if !program.x25519_key_valid(key) {
		fmt.eprintfln("termctl peer add: %q is not a valid x25519:<base64> key", key)
		return EXIT_USAGE
	}
	old_key, exists, code := _peer_preflight_pin(name, key, replace, helper)
	if code != EXIT_OK do return code
	if exists && old_key == key && !replace {
		fmt.printfln("%s is pinned to this key already", name)
		return EXIT_OK
	}
	pin_path, ok := peer_pin_path(name)
	if !ok {
		fmt.eprintln("termctl peer add: cannot resolve peer config directory")
		return EXIT_ERROR
	}
	if !peer_pin_write(pin_path, key) {
		fmt.eprintfln("termctl peer add: cannot write %s", pin_path)
		return EXIT_ERROR
	}
	if replace {
		if gpath, gok := grant_path(name); gok && os.exists(gpath) {
			_ = _peer_unlink_regular(gpath)
		}
		_peer_revoke_active_clients(name)
	}
	if exists && old_key != key {
		_peer_revoke_active_clients(name)
		_ = _peer_unlink_live(name)
	}
	fmt.printfln("pinned %s (deny-all)", name)
	return EXIT_OK
}

@(private = "file")
_peer_add_file :: proc(file: string, replace: bool, ask: Grant_Auth, data: rawptr, helper: string) -> int {
	res := program.contract_load(file)
	if !res.ok {
		fmt.eprintfln("termctl peer add: %s", res.err)
		return EXIT_USAGE
	}
	if !res.has_peer || !program.x25519_key_valid(res.peer_key) {
		fmt.eprintfln("termctl peer add: %s: missing valid peer.key", file)
		return EXIT_USAGE
	}
	name := res.name
	if len(name) == 0 {
		name = strings.trim_suffix(filepath.base(file), ".lua")
	}
	if problem := grant_name_problem(name); problem != "" {
		fmt.eprintfln("termctl peer add: %s", problem)
		return EXIT_USAGE
	}

	old_key, exists, code := _peer_preflight_pin(name, res.peer_key, replace, helper)
	if code != EXIT_OK do return code

	has_allow := res.has_allow && grant_contract_has_any(res.contract)
	gpath, gok := grant_path(name)
	if !gok {
		fmt.eprintln("termctl peer add: cannot resolve grant directory")
		return EXIT_ERROR
	}
	pin_path, pok := peer_pin_path(name)
	if !pok {
		fmt.eprintln("termctl peer add: cannot resolve peer config directory")
		return EXIT_ERROR
	}

	if !has_allow {
		if exists && !replace && old_key == res.peer_key {
			fmt.printfln("%s is pinned to this key already", name)
			return EXIT_OK
		}
		if !peer_pin_write(pin_path, res.peer_key) {
			fmt.eprintfln("termctl peer add: cannot write %s", pin_path)
			return EXIT_ERROR
		}
		// Replacing with a peer-only file resets to default-deny.
		if replace && os.exists(gpath) {
			_ = _peer_unlink_regular(gpath)
			_peer_revoke_active_clients(name)
		}
		if exists && old_key != res.peer_key {
			_peer_revoke_active_clients(name)
			_ = _peer_unlink_live(name)
		}
		fmt.printfln("pinned %s (deny-all)", name)
		return EXIT_OK
	}

	// Validate allow expiry & canonical round-trip BEFORE requesting OS auth.
	now := time.to_unix_nanoseconds(time.now())
	if res.has_expires_at && now >= res.expires_at {
		fmt.eprintfln("termctl peer add: %s: contract already expired", file)
		return EXIT_USAGE
	}
	deadline := i64(0)
	if max_dur := grant_contract_max_duration(res.contract); max_dur > 0 {
		deadline = now + i64(max_dur)
		if res.has_expires_at && res.expires_at < deadline {
			deadline = res.expires_at
		}
	} else if res.has_expires_at {
		deadline = res.expires_at
	}
	src := grant_canonical_source(name, res.contract, deadline)
	verify := program.contract_eval(src, fmt.tprintf("@termctl peer add %s", name))
	if !verify.ok {
		fmt.eprintfln("termctl peer add: internal validation failed: %s", verify.err)
		return EXIT_ERROR
	}
	if os.exists(gpath) && !replace {
		fmt.eprintfln("termctl peer add: grant %s exists (use --replace)", name)
		return EXIT_ERROR
	}

	reason := fmt.tprintf("termctl peer add %s", name)
	_, auth_err := ask(reason, posix.STDIN_FILENO, data)
	if auth_err != .None {
		fmt.eprintfln("termctl peer add: Auth_Failed (%s)", _grant_auth_text(auth_err))
		return EXIT_REJECTED
	}

	if !peer_pin_write(pin_path, res.peer_key) {
		fmt.eprintfln("termctl peer add: cannot write %s", pin_path)
		return EXIT_ERROR
	}
	if !grant_write(gpath, src) {
		// Roll back pin so we never leave a half-applied state.
		if exists do _ = peer_pin_write(pin_path, old_key)
		else do _ = _peer_unlink_regular(pin_path)
		fmt.eprintfln("termctl peer add: cannot write %s", gpath)
		return EXIT_ERROR
	}
	if exists && old_key != res.peer_key {
		_ = _peer_unlink_live(name)
	}
	fmt.printfln("pinned %s (%s)", name, _grant_expiry_text(deadline))
	return EXIT_OK
}

// _peer_preflight_pin checks StrictModes, duplicate names, duplicate keys across
// peers, and refuses pinning this node's own key.
@(private = "file")
_peer_preflight_pin :: proc(name, key: string, replace: bool, helper: string) -> (old_key: string, exists: bool, code: int) {
	pins_dir := peer_pins_dir()
	if len(pins_dir) == 0 {
		fmt.eprintln("termctl peer add: neither XDG_CONFIG_HOME nor HOME is set")
		return "", false, EXIT_ERROR
	}
	if os.exists(pins_dir) {
		if problem := _peer_check_dir_safe(pins_dir); problem != "" {
			fmt.eprintfln("termctl peer add: %s", problem)
			return "", false, EXIT_ERROR
		}
		entries, err := os.read_all_directory_by_path(pins_dir, context.temp_allocator)
		if err != nil {
			fmt.eprintfln("termctl peer add: cannot read %s", pins_dir)
			return "", false, EXIT_ERROR
		}
		for e in entries {
			if !strings.has_suffix(e.name, ".pub") || strings.has_prefix(e.name, ".") do continue
			pname := e.name[:len(e.name) - len(".pub")]
			k, perr := peer_pin_read(e.fullpath)
			if perr != "" {
				fmt.eprintfln("termctl peer add: existing pin %q is unsafe: %s", pname, perr)
				return "", false, EXIT_ERROR
			}
			if pname == name {
				exists = true
				old_key = k
				if !replace && k != key {
					fmt.eprintfln("termctl peer add: %s is already pinned to a different key (use --replace)", name)
					return old_key, true, EXIT_ERROR
				}
			} else if k == key {
				fmt.eprintfln("termctl peer add: this key is already pinned as %q", pname)
				return "", false, EXIT_ERROR
			}
		}
	}
	// Refuse pinning this node's own public key when identity.key exists.
	if own := _peer_own_key_if_exists(helper); own != "" && own == key {
		fmt.eprintln("termctl peer add: cannot pin this node's own identity key")
		return "", false, EXIT_ERROR
	}
	return old_key, exists, EXIT_OK
}

// ---- peer revoke ----

app_cli_peer_revoke :: proc(args: []string) -> int {
	if len(args) > 0 && is_help(args[0]) {
		fmt.println("usage: termctl peer revoke <name>\n\nRemove a peer's inbound grant and disconnect its active clients immediately (no OS auth; keeps the pinned key).")
		return EXIT_OK
	}
	if len(args) != 1 {
		fmt.eprintln("usage: termctl peer revoke <name>")
		return EXIT_USAGE
	}
	name := args[0]
	if problem := grant_name_problem(name); problem != "" {
		fmt.eprintfln("termctl peer revoke: %s", problem)
		return EXIT_USAGE
	}
	pin_path, pok := peer_pin_path(name)
	gpath, gok := grant_path(name)
	if !pok || !gok {
		fmt.eprintln("termctl peer revoke: cannot resolve config directories")
		return EXIT_ERROR
	}
	has_pin := os.exists(pin_path)
	has_grant := os.exists(gpath)
	if !has_pin && !has_grant {
		fmt.eprintfln("termctl peer revoke: unknown peer %q", name)
		return EXIT_ERROR
	}
	if has_grant {
		if !_peer_unlink_regular(gpath) {
			fmt.eprintfln("termctl peer revoke: cannot remove %s", gpath)
			return EXIT_ERROR
		}
	}
	kicked := _peer_revoke_active_clients(name)
	fmt.printfln("revoked %s (pin kept, disconnected %d active client(s))", name, kicked)
	return EXIT_OK
}

// ---- peer rm ----

app_cli_peer_rm :: proc(args: []string) -> int {
	if len(args) > 0 && is_help(args[0]) {
		fmt.println("usage: termctl peer rm <name>\n\nRemove a peer's pin and grant, and terminate any active bridge immediately (no OS auth).")
		return EXIT_OK
	}
	if len(args) != 1 {
		fmt.eprintln("usage: termctl peer rm <name>")
		return EXIT_USAGE
	}
	name := args[0]
	if problem := grant_name_problem(name); problem != "" {
		fmt.eprintfln("termctl peer rm: %s", problem)
		return EXIT_USAGE
	}
	pin_path, pok := peer_pin_path(name)
	gpath, gok := grant_path(name)
	if !pok || !gok {
		fmt.eprintln("termctl peer rm: cannot resolve config directories")
		return EXIT_ERROR
	}
	ctl_path, has_ctl := _peer_ctl_path(name)
	has_pin := os.exists(pin_path)
	has_grant := os.exists(gpath)
	if !has_pin && !has_grant && (!has_ctl || !os.exists(ctl_path)) {
		fmt.eprintfln("termctl peer rm: no peer named %q", name)
		return EXIT_ERROR
	}
	if has_pin {
		if !_peer_unlink_regular(pin_path) {
			fmt.eprintfln("termctl peer rm: cannot remove %s", pin_path)
			return EXIT_ERROR
		}
	}
	if has_grant {
		if !_peer_unlink_regular(gpath) {
			fmt.eprintfln("termctl peer rm: cannot remove %s", gpath)
			return EXIT_ERROR
		}
	}
	ended_bridge := _peer_unlink_live(name)
	kicked := _peer_revoke_active_clients(name)
	if ended_bridge {
		fmt.printfln("removed %s (bridge terminated, disconnected %d active client(s))", name, kicked)
	} else {
		fmt.printfln("removed %s", name)
	}
	return EXIT_OK
}

// ---- peer ls ----

app_cli_peer_ls :: proc(args: []string) -> int {
	if len(args) > 0 && is_help(args[0]) {
		fmt.println("usage: termctl peer ls [--json]\n\nList pinned peers, live bridge state, and inbound grant status.")
		return EXIT_OK
	}
	as_json, ok := _parse_json_flag(args, "usage: termctl peer ls [--json]")
	if !ok do return EXIT_USAGE
	grants := grant_list()
	peers, has_err := peer_collect_list(grants)
	if as_json {
		fmt.println(_peers_json_text(peers))
	} else {
		_print_peers_table(peers)
	}
	return EXIT_ERROR if has_err else EXIT_OK
}

// peer_collect_list combines pinned keys (with StrictModes checks), live bridge
// status via peers/<name>.ctl, and grant status from grants/<name>.lua.
@(private = "package")
peer_collect_list :: proc(grants: []Grant_Entry, allocator := context.temp_allocator) -> (rows: []Peer_Ls_Row, has_err: bool) {
	dir := peer_pins_dir(allocator)
	if len(dir) == 0 || !os.exists(dir) do return nil, false
	if derr := _peer_check_dir_safe(dir); derr != "" {
		return nil, true
	}
	entries, rerr := os.read_all_directory_by_path(dir, allocator)
	if rerr != nil do return nil, true

	dir_buf: [256]u8
	sdir, sdir_err := rt.session_dir(dir_buf[:])
	now := time.to_unix_nanoseconds(time.now())

	out := make([dynamic]Peer_Ls_Row, allocator)
	for e in entries {
		if !strings.has_suffix(e.name, ".pub") || strings.has_prefix(e.name, ".") do continue
		name := e.name[:len(e.name) - len(".pub")]
		if len(name) == 0 || grant_name_problem(name) != "" do continue

		key, perr := peer_pin_read(e.fullpath, allocator)
		if perr != "" do has_err = true

		bridge := "inactive"
		if sdir_err.kind == .None {
			cpath, jerr := filepath.join({sdir, "peers", fmt.tprintf("%s%s", name, PEER_CTL_SUFFIX)}, context.temp_allocator)
			if jerr == nil {
				if _, alive := peer_ctl_call(cpath, "status", PEER_CTL_TIMEOUT); alive {
					bridge = "active"
				}
			}
		}

		gstatus := "deny-all"
		for g in grants {
			if g.name != name do continue
			if len(g.err) > 0 {
				gstatus = "error"
			} else if g.expires_at > 0 && g.expires_at <= now {
				gstatus = "expired"
			} else {
				gstatus = "active"
			}
			break
		}
		append(&out, Peer_Ls_Row{name = name, key = key, bridge = bridge, grant = gstatus, error = perr})
	}
	slice.sort_by(out[:], proc(a, b: Peer_Ls_Row) -> bool { return a.name < b.name })
	return out[:], has_err
}

// peer_count_live_bridges counts peer bridges in session_dir/peers/*.ctl that
// actually answer a status query (ignoring stale sockets left by crashed bridges).
@(private = "package")
peer_count_live_bridges :: proc(session_dir: string) -> int {
	peers_dir, jerr := filepath.join({session_dir, "peers"}, context.temp_allocator)
	if jerr != nil || !os.exists(peers_dir) do return 0
	entries, err := os.read_all_directory_by_path(peers_dir, context.temp_allocator)
	if err != nil do return 0
	count := 0
	for e in entries {
		if e.type == .Directory || !strings.has_suffix(e.name, PEER_CTL_SUFFIX) do continue
		if _, alive := peer_ctl_call(e.fullpath, "status", 200); alive {
			count += 1
		}
	}
	return count
}

// ---- Store & StrictModes helpers ----

peer_bridge_dir :: proc(allocator := context.temp_allocator) -> string {
	base := os.get_env("XDG_CONFIG_HOME", allocator)
	if len(base) == 0 {
		home := os.get_env("HOME", allocator)
		if len(home) == 0 do return ""
		base = filepath.join({home, ".config"}, allocator) or_else ""
	}
	if len(base) == 0 do return ""
	return filepath.join({base, rt.APP_NAME, "bridge"}, allocator) or_else ""
}

peer_pins_dir :: proc(allocator := context.temp_allocator) -> string {
	bdir := peer_bridge_dir(allocator)
	if len(bdir) == 0 do return ""
	return filepath.join({bdir, "peers"}, allocator) or_else ""
}

peer_pin_path :: proc(name: string, allocator := context.temp_allocator) -> (path: string, ok: bool) {
	if grant_name_problem(name) != "" do return "", false
	dir := peer_pins_dir(allocator)
	if len(dir) == 0 do return "", false
	return filepath.join({dir, fmt.tprintf("%s.pub", name)}, allocator) or_else "", true
}

// peer_pin_read enforces StrictModes 0600 (regular file, no symlink, owned by
// current UID, no group/other perms) via open(O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
// + fstat to avoid check-then-open TOCTOU races.
peer_pin_read :: proc(path: string, allocator := context.temp_allocator) -> (key: string, err: string) {
	if problem := _peer_check_dir_safe(filepath.dir(path)); problem != "" {
		return "", problem
	}
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	fd := posix.open(cpath, {.NONBLOCK, .CLOEXEC} | plat_ipc.open_nofollow())
	if fd < 0 {
		if posix.errno() == .ELOOP {
			return "", fmt.tprintf("%s: refuses symlink", path)
		}
		return "", fmt.tprintf("%s: cannot open pin file", path)
	}
	defer posix.close(fd)
	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK {
		return "", fmt.tprintf("%s: cannot stat pin file", path)
	}
	if !posix.S_ISREG(st.st_mode) {
		return "", fmt.tprintf("%s: not a regular file", path)
	}
	if st.st_uid != posix.geteuid() {
		return "", fmt.tprintf("%s: not owned by current user", path)
	}
	if st.st_mode & {.IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH} != {} {
		return "", fmt.tprintf("%s: permissions too loose (chmod 0600)", path)
	}
	buf: [1024]u8
	total := 0
	for total < len(buf) {
		n := posix.read(fd, raw_data(buf[total:]), uint(len(buf) - total))
		if n < 0 && posix.errno() == .EINTR do continue
		if n <= 0 do break
		total += int(n)
	}
	for line in strings.split_lines(string(buf[:total]), context.temp_allocator) {
		trimmed := strings.trim_space(line)
		if len(trimmed) == 0 || strings.has_prefix(trimmed, "#") do continue
		if !program.x25519_key_valid(trimmed) {
			return "", fmt.tprintf("%s: invalid x25519 key", path)
		}
		return strings.clone(trimmed, allocator), ""
	}
	return "", fmt.tprintf("%s: empty pin file", path)
}

// peer_pin_write atomically writes <key>\n with mode 0600 inside 0700 dirs.
peer_pin_write :: proc(path, key: string) -> bool {
	peers_dir := filepath.dir(path)
	bridge_dir := filepath.dir(peers_dir)
	term_dir := filepath.dir(bridge_dir)
	_ = os.make_directory_all(filepath.dir(term_dir))
	if !_peer_ensure_dir(term_dir, false) do return false
	if !_peer_ensure_dir(bridge_dir, true) do return false
	if !_peer_ensure_dir(peers_dir, true) do return false

	cpath := _peer_cstr(path)
	st: posix.stat_t
	if posix.lstat(cpath, &st) == .OK {
		if posix.S_ISLNK(st.st_mode) || !posix.S_ISREG(st.st_mode) do return false
		if st.st_uid != posix.geteuid() do return false
	}

	tmp := fmt.tprintf("%s/.tmp.%d", peers_dir, posix.getpid())
	ctmp := _peer_cstr(tmp)
	_ = posix.unlink(ctmp)
	fd := posix.open(ctmp, {.WRONLY, .CREAT, .EXCL, .CLOEXEC} | plat_ipc.open_nofollow(), posix.mode_t{.IRUSR, .IWUSR})
	if fd < 0 do return false
	content := fmt.tprintf("%s\n", key)
	wrote := _peer_write_all(fd, transmute([]u8)content)
	posix.close(fd)
	if !wrote || posix.rename(ctmp, cpath) != 0 {
		_ = posix.unlink(ctmp)
		return false
	}
	return true
}

@(private = "file")
_peer_ensure_dir :: proc(dir: string, strict: bool) -> bool {
	cdir := _peer_cstr(dir)
	if posix.mkdir(cdir, posix.S_IRWXU) != .OK && posix.errno() != .EEXIST do return false
	if strict do return _peer_check_dir_safe(dir) == ""
	return true
}

@(private = "file")
_peer_check_dir_safe :: proc(dir: string) -> string {
	st: posix.stat_t
	if posix.lstat(_peer_cstr(dir), &st) != .OK {
		return fmt.tprintf("%s: cannot stat peer directory", dir)
	}
	if posix.S_ISLNK(st.st_mode) {
		return fmt.tprintf("%s: peer directory must not be a symlink", dir)
	}
	if !posix.S_ISDIR(st.st_mode) {
		return fmt.tprintf("%s: peer path is not a directory", dir)
	}
	if st.st_uid != posix.geteuid() {
		return fmt.tprintf("%s: peer directory is not owned by current user", dir)
	}
	if _peer_mode_bits(st) & 0o077 != 0 {
		return fmt.tprintf("%s: peer directory permissions are too open (expected 0700)", dir)
	}
	return ""
}

@(private = "file")
_peer_check_file_safe :: proc(path: string) -> string {
	if derr := _peer_check_dir_safe(filepath.dir(path)); derr != "" do return derr
	st: posix.stat_t
	if posix.lstat(_peer_cstr(path), &st) != .OK {
		return fmt.tprintf("%s: cannot stat pin file", path)
	}
	if posix.S_ISLNK(st.st_mode) {
		return fmt.tprintf("%s: pin file must not be a symlink", path)
	}
	if !posix.S_ISREG(st.st_mode) {
		return fmt.tprintf("%s: pin file must be a regular file", path)
	}
	if st.st_uid != posix.geteuid() {
		return fmt.tprintf("%s: pin file is not owned by current user", path)
	}
	if _peer_mode_bits(st) & 0o077 != 0 {
		return fmt.tprintf("%s: pin file permissions are too open (expected 0600)", path)
	}
	return ""
}

@(private = "package")
_peer_mode_bits :: proc(st: posix.stat_t) -> int {
	return int(transmute(intrinsics.type_bit_set_underlying_type(posix.mode_t))st.st_mode) & 0o777
}

@(private = "file")
_peer_unlink_regular :: proc(path: string) -> bool {
	cpath := _peer_cstr(path)
	st: posix.stat_t
	if posix.lstat(cpath, &st) != .OK do return false
	if posix.S_ISLNK(st.st_mode) || !posix.S_ISREG(st.st_mode) do return false
	if st.st_uid != posix.geteuid() do return false
	return posix.unlink(cpath) == .OK
}

// ---- Control socket & daemon revocation helpers ----

@(private = "file")
_peer_ctl_path :: proc(name: string) -> (string, bool) {
	dir_buf: [256]u8
	ep, err := rt.session_endpoint(dir_buf[:])
	if err.kind != .None do return "", false
	p, jerr := filepath.join({ep.dir, "peers", fmt.tprintf("%s%s", name, PEER_CTL_SUFFIX)}, context.temp_allocator)
	if jerr != nil do return "", false
	return p, true
}

// peer_ctl_call sends one line request ("status" or "unlink") to a bridge
// control socket and reads the one-line JSON reply within timeout_ms.
peer_ctl_call :: proc(path, req: string, timeout_ms: i32, allocator := context.temp_allocator) -> (reply: string, alive: bool) {
	addr := posix.sockaddr_un{sun_family = .UNIX}
	when ODIN_OS == .Darwin do addr.sun_len = c.uchar(size_of(posix.sockaddr_un))
	if len(path) == 0 || len(path) >= len(addr.sun_path) do return "", false
	copy(addr.sun_path[:], transmute([]u8)path)

	fd := posix.socket(.UNIX, .STREAM, {})
	if fd < 0 do return "", false
	defer posix.close(fd)

	_ = posix.fcntl(fd, .SETFL, posix.fcntl(fd, .GETFL) | c.int(posix.O_NONBLOCK))
	if posix.connect(fd, cast(^posix.sockaddr)&addr, size_of(posix.sockaddr_un)) != .OK {
		e := posix.errno()
		if e != .EINPROGRESS && e != .EAGAIN do return "", false
		pfd := posix.pollfd{fd = fd, events = {.OUT}}
		if posix.poll(&pfd, 1, timeout_ms) <= 0 do return "", false
	}

	line := fmt.tprintf("%s\n", req)
	if !_peer_write_all_timeout(fd, transmute([]u8)line, timeout_ms) do return "", false

	buf: [1024]u8
	got := 0
	for got < len(buf) {
		pfd := posix.pollfd{fd = fd, events = {.IN}}
		r := posix.poll(&pfd, 1, timeout_ms)
		if r < 0 && posix.errno() == .EINTR do continue
		if r <= 0 do break
		n := posix.read(fd, raw_data(buf[got:]), uint(len(buf) - got))
		if n < 0 && posix.errno() == .EINTR do continue
		if n <= 0 do break
		got += int(n)
		if strings.index_byte(string(buf[:got]), '\n') >= 0 do break
	}
	if got == 0 do return "", false
	text := strings.trim_space(string(buf[:got]))
	if len(text) == 0 do return "", false
	return strings.clone(text, allocator), true
}

@(private = "file")
_peer_unlink_live :: proc(name: string) -> bool {
	cpath, ok := _peer_ctl_path(name)
	if !ok do return false
	if _, alive := peer_ctl_call(cpath, "unlink", PEER_CTL_TIMEOUT); !alive do return false
	deadline := time.tick_now()._nsec + i64(PEER_UNLINK_WAIT)
	for os.exists(cpath) && time.tick_now()._nsec < deadline {
		time.sleep(20 * time.Millisecond)
	}
	return true
}

// _peer_revoke_active_clients disconnects every active remote client matching
// principal `name` on the local session core (if running). Never auto-spawns.
@(private = "file")
_peer_revoke_active_clients :: proc(name: string) -> int {
	c: plat_ipc.Client
	if err := api.api_open(&c, false); err.kind != .None do return 0
	defer plat_ipc.client_close(&c)

	a, cerr := plat_ipc.client_call(&c, proto.MSG_CLIENTS, nil, {timeout = STATUS_TIMEOUT})
	if cerr.kind != .None do return 0
	r := codec.wire_reader(a.body)
	n := int(codec.wr_u32(&r))
	if !r.ok || n < 0 || n > len(a.body) do return 0
	rows := make([]proto.Client_Row, n, context.temp_allocator)
	for &row in rows do row = proto.dec_client_row(&r)
	if !r.ok do return 0

	kicked := 0
	for row in rows {
		if !row.remote || row.principal != name do continue
		id := row.id
		b := [4]u8{u8(id), u8(id >> 8), u8(id >> 16), u8(id >> 24)}
		if _, rerr := plat_ipc.client_call(&c, proto.MSG_CLIENT_REVOKE, b[:], {timeout = STATUS_TIMEOUT}); rerr.kind == .None {
			kicked += 1
		}
	}
	return kicked
}

// ---- Helper process invocation ----

@(private = "file")
_peer_own_key_if_exists :: proc(helper: string) -> string {
	if helper == "" do return ""
	bdir := peer_bridge_dir()
	if len(bdir) == 0 do return ""
	id_path, jerr := filepath.join({bdir, "identity.key"}, context.temp_allocator)
	if jerr != nil || !os.exists(id_path) do return ""
	out, ok := _peer_capture_stdout({helper, "id"})
	if !ok do return ""
	first := strings.trim_space(strings.split_lines(out, context.temp_allocator)[0])
	return first if program.x25519_key_valid(first) else ""
}

@(private = "file")
_peer_exec_passthrough :: proc(cmd: []string) -> int {
	argv := make([]cstring, len(cmd) + 1, context.temp_allocator)
	for a, i in cmd do argv[i] = _peer_cstr(a)
	argv[len(cmd)] = nil
	pid := posix.fork()
	if pid < 0 {
		fmt.eprintln("termctl peer: fork failed")
		return EXIT_ERROR
	}
	if pid == 0 {
		posix.execv(argv[0], raw_data(argv))
		posix._exit(127)
	}
	status: c.int
	for posix.waitpid(pid, &status, {}) == -1 && posix.errno() == .EINTR {}
	if posix.WIFEXITED(status) do return int(posix.WEXITSTATUS(status))
	return EXIT_ERROR
}

@(private = "file")
_peer_capture_stdout :: proc(cmd: []string) -> (string, bool) {
	fds: [2]posix.FD
	if posix.pipe(&fds) != .OK do return "", false
	argv := make([]cstring, len(cmd) + 1, context.temp_allocator)
	for a, i in cmd do argv[i] = _peer_cstr(a)
	argv[len(cmd)] = nil
	pid := posix.fork()
	if pid < 0 {
		posix.close(fds[0])
		posix.close(fds[1])
		return "", false
	}
	if pid == 0 {
		posix.close(fds[0])
		posix.dup2(fds[1], posix.STDOUT_FILENO)
		posix.close(fds[1])
		null_fd := posix.open("/dev/null", {.WRONLY})
		if null_fd >= 0 {
			posix.dup2(null_fd, posix.STDERR_FILENO)
			posix.close(null_fd)
		}
		posix.execv(argv[0], raw_data(argv))
		posix._exit(127)
	}
	posix.close(fds[1])
	defer posix.close(fds[0])
	b := strings.builder_make(context.temp_allocator)
	buf: [512]u8
	for {
		n := posix.read(fds[0], raw_data(buf[:]), len(buf))
		if n < 0 && posix.errno() == .EINTR do continue
		if n <= 0 do break
		strings.write_bytes(&b, buf[:n])
	}
	status: c.int
	for posix.waitpid(pid, &status, {}) == -1 && posix.errno() == .EINTR {}
	if !posix.WIFEXITED(status) || posix.WEXITSTATUS(status) != 0 do return "", false
	return strings.to_string(b), true
}

@(private = "file")
_peer_write_all :: proc(fd: posix.FD, data: []u8) -> bool {
	for off := 0; off < len(data); {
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
_peer_write_all_timeout :: proc(fd: posix.FD, data: []u8, timeout_ms: i32) -> bool {
	for off := 0; off < len(data); {
		pfd := posix.pollfd{fd = fd, events = {.OUT}}
		r := posix.poll(&pfd, 1, timeout_ms)
		if r < 0 && posix.errno() == .EINTR do continue
		if r <= 0 do return false
		n := posix.write(fd, raw_data(data[off:]), uint(len(data)) - uint(off))
		if n > 0 {
			off += int(n)
			continue
		}
		if n < 0 && (posix.errno() == .EINTR || posix.errno() == .EAGAIN) do continue
		return false
	}
	return true
}

@(private = "file")
_peer_cstr :: proc(s: string) -> cstring { return fmt.ctprintf("%s", s) }

@(private = "file")
_peer_os_auth :: proc(reason: string, tty: posix.FD, data: rawptr) -> (osauth.Auth_Method, osauth.Auth_Error) {
	_ = data
	return osauth.osauth_ask(reason, tty)
}
