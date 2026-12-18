package cli

// `termctl docs [topik | install | uninstall | status]`:
// offline built-in reference docs and agent-host SKILL.md installation.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import decimal "../../../packages/decimal"

// BIN_NAMES: the user-facing binaries `docs install` links into ~/.local/bin
// (`termd` and `term-bridge` are internal helpers kept off $PATH).
BIN_NAMES :: [?]string{"term", "termctl"}

Agent_Host :: struct {
	name:        string,
	detect_dir:  string,
	skills_path: string,
}

@(private = "file")
AGENT_HOSTS := []Agent_Host{
	{"Gemini CLI / AGY", ".gemini", ".gemini/config/skills/term"},
	{"Claude Code",      ".claude", ".claude/skills/term"},
	{"Codex",            ".codex",  ".codex/skills/term"},
	{"OpenCode",         ".config/opencode", ".config/opencode/skills/term"},
	{"Pi Agent",         ".pi",     ".pi/agent/skills/term"},
	{"Global AI Skills", ".config/ai", ".config/ai/skills/term"},
	{"Agents Standard",  ".agents", ".agents/skills/term"},
}

app_cli_docs :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.println(TERM_DOCS_OVERVIEW)
		return EXIT_OK
	}
	if len(args) > 1 {
		return _docs_usage(EXIT_USAGE)
	}
	switch args[0] {
	case "install":                return app_cli_docs_install()
	case "uninstall":              return app_cli_docs_uninstall()
	case "status":                 return app_cli_docs_status()
	case "--help", "-h", "help":   return _docs_usage(EXIT_OK)
	}
	if content, ok := docs_topic_content(args[0]); ok {
		fmt.println(content)
		return EXIT_OK
	}
	fmt.eprintfln("termctl docs: unknown topic or subcommand %q", args[0])
	return _docs_usage(EXIT_USAGE)
}

app_cli_docs_install :: proc() -> int {
	home := os.get_env("HOME", context.temp_allocator)
	if len(home) == 0 do return EXIT_ERROR
	fmt.println("Installing term docs/skill for detected AI agent hosts...")
	count := 0
	for h in AGENT_HOSTS {
		detect_full, _ := filepath.join({home, h.detect_dir}, context.temp_allocator)
		if !os.exists(detect_full) do continue
		skill_dir, _ := filepath.join({home, h.skills_path}, context.temp_allocator)
		_ = os.make_directory_all(skill_dir)
		skill_file, _ := filepath.join({skill_dir, "SKILL.md"}, context.temp_allocator)
		if os.write_entire_file(skill_file, TERM_DOCS_SKILL_CONTENT) == nil {
			fmt.printfln("  ✔ %-20s -> ~/%s/SKILL.md", h.name, h.skills_path)
			count += 1
		}
	}
	_ensure_local_bin_symlink(home)
	fmt.printfln("Install complete: %d agent host(s) updated.", count)
	return EXIT_OK
}

app_cli_docs_status :: proc() -> int {
	home := os.get_env("HOME", context.temp_allocator)
	if len(home) == 0 do return EXIT_ERROR
	fmt.println("Term Docs / Agent Host Status:")
	for h in AGENT_HOSTS {
		detect_full, _ := filepath.join({home, h.detect_dir}, context.temp_allocator)
		if !os.exists(detect_full) {
			fmt.printfln("  - %-20s [host not detected]", h.name)
			continue
		}
		switch _docs_state(home, h) {
		case .Current:  fmt.printfln("  ✔ %-20s [installed: ~/%s/SKILL.md]", h.name, h.skills_path)
		case .Outdated: fmt.printfln("  ! %-20s [outdated: run termctl docs install]", h.name)
		case .Newer:    fmt.printfln("  ! %-20s [newer than this build: kept]", h.name)
		case .Edited:   fmt.printfln("  ! %-20s [edited locally: termctl docs install resets it]", h.name)
		case .Missing:  fmt.printfln("  ! %-20s [host active, docs missing]", h.name)
		}
	}
	for name in BIN_NAMES {
		bin_path, _ := filepath.join({home, ".local/bin", name}, context.temp_allocator)
		if os.exists(bin_path) {
			fmt.printfln("  ✔ %-20s [installed: %s]", name, bin_path)
		} else {
			fmt.printfln("  ! %-20s [missing: ~/.local/bin/%s]", name, name)
		}
	}
	return EXIT_OK
}

app_cli_docs_uninstall :: proc() -> int {
	home := os.get_env("HOME", context.temp_allocator)
	if len(home) == 0 do return EXIT_ERROR
	fmt.println("Uninstalling term docs/skill from detected AI agent hosts...")
	for h in AGENT_HOSTS {
		skill_file, _ := filepath.join({home, h.skills_path, "SKILL.md"}, context.temp_allocator)
		if os.exists(skill_file) {
			_ = os.remove(skill_file)
			fmt.printfln("  ✔ Removed ~/%s/SKILL.md", h.skills_path)
		}
	}
	return EXIT_OK
}

// Docs_State compares an installed SKILL.md with this build's by
// TERM_DOCS_REVISION; Edited = same revision, other bytes.
Docs_State :: enum { Missing, Current, Outdated, Newer, Edited }

@(private = "file")
_docs_state :: proc(home: string, h: Agent_Host) -> Docs_State {
	skill_file, _ := filepath.join({home, h.skills_path, "SKILL.md"}, context.temp_allocator)
	data, err := os.read_entire_file(skill_file, context.temp_allocator)
	if err != nil do return .Missing
	if string(data) == TERM_DOCS_SKILL_CONTENT do return .Current
	ours, _ := _docs_revision(TERM_DOCS_REVISION_MARK)
	theirs, _ := _docs_revision(string(data))
	if theirs < ours do return .Outdated
	if theirs > ours do return .Newer
	return .Edited
}

// _docs_revision reads the last revision mark in s; a missing or malformed
// mark is revision 0, older than any build that writes one.
@(private = "file")
_docs_revision :: proc(s: string) -> (rev: u32, ok: bool) {
	MARK_PREFIX :: "<!-- term-docs-revision: "
	at := strings.last_index(s, MARK_PREFIX)
	if at < 0 do return 0, false
	rest := s[at + len(MARK_PREFIX):]
	end := strings.index(rest, " -->")
	if end <= 0 do return 0, false
	v, v_ok := decimal.parse_u32(rest[:end])
	if !v_ok do return 0, false
	return v, true
}

// app_docs_refresh rewrites installed docs that an older build wrote; a newer
// or locally edited skill, and an uninstalled host, are left as they are.
app_docs_refresh :: proc(home: string) {
	for h in AGENT_HOSTS {
		if _docs_state(home, h) != .Outdated do continue
		skill_file, _ := filepath.join({home, h.skills_path, "SKILL.md"}, context.temp_allocator)
		_ = os.write_entire_file(skill_file, TERM_DOCS_SKILL_CONTENT)
	}
}

@(private = "file")
_resolve_real_binary :: proc() -> string {
	exe, err := os.get_executable_path(context.temp_allocator)
	if err != nil || len(exe) == 0 do return ""
	cpath := strings.clone_to_cstring(exe, context.temp_allocator)
	buf: [4096]u8
	if rp := posix.realpath(cpath, raw_data(buf[:])); rp != nil {
		return strings.clone_from_cstring(cstring(rp), context.temp_allocator)
	}
	return exe
}

// _ensure_local_bin_symlink links each of BIN_NAMES in ~/.local/bin to the
// binary of that name beside this one (bin/ or Term.app/Contents/MacOS); a
// name with no binary there keeps whatever link it has.
@(private)
_ensure_local_bin_symlink :: proc(home: string) {
	local_bin, _ := filepath.join({home, ".local/bin"}, context.temp_allocator)
	if os.make_directory_all(local_bin) != nil do return
	self := _resolve_real_binary()
	if len(self) == 0 do return
	bin_dir := filepath.dir(self)
	for name in BIN_NAMES {
		src, _ := filepath.join({bin_dir, name}, context.temp_allocator)
		if !os.exists(src) do continue
		link, _ := filepath.join({local_bin, name}, context.temp_allocator)
		if link == src do continue
		_ = os.remove(link)
		if os.symlink(src, link) == os.ERROR_NONE {
			fmt.printfln("  ✔ Created CLI symlink %s -> %s", link, src)
		}
	}
}

@(private = "file")
_docs_usage :: proc(code: int) -> int {
	fmt.println("usage: termctl docs [session | peer | grant | daemon | program | define | osc]")
	fmt.println("       termctl docs <install | uninstall | status>")
	fmt.println()
	fmt.println("Built-in offline reference documentation & AI agent host integration:")
	fmt.println("  (no arg)    Print overview documentation")
	fmt.println("  <topic>     Print focused docs: session, peer, grant, daemon, program, define, osc")
	fmt.println("  install     Install docs/SKILL.md to detected AI agent hosts")
	fmt.println("  uninstall   Remove docs/SKILL.md from detected AI agent hosts")
	fmt.println("  status      Show detected hosts and installation status")
	return code
}
