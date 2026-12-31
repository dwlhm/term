package cli

// Unit, edge-case, and security tests for Sprint 02:
//   - 11 reserved global verbs & '.' rejected in `termctl new --name`
//   - '.' target outside $TERM_SESSION_ID
//   - `termctl ls` filters (--peer, --grant, --program, --all, --json)
//   - `termctl docs` topics + install/status/uninstall/refresh
//   - Path traversal / control-char rejection on --session-dir & --peer

import "core:encoding/json"
import "core:fmt"
import "core:hash"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import proto "../../../packages/session_wire"
import rt "../../features/session_runtime"
import "../testenv"

@(test)
test_new_rejects_all_reserved_names_and_dot :: proc(t: ^testing.T) {
	spec: proto.Spawn_Msg
	o: New_Only
	for verb in RESERVED_GLOBAL_VERBS {
		testing.expectf(t, !app_cli_parse_new({"--name", verb}, &spec, &o), "reserved %q must be rejected", verb)
		testing.expectf(t, app_cli_termctl({"new", "--name", verb}) == EXIT_USAGE, "termctl new --name %q must exit 2", verb)
	}
	testing.expect(t, !app_cli_parse_new({"--name", "."}, &spec, &o), "'.' must be rejected")
	testing.expect_value(t, app_cli_termctl({"new", "--name", "."}), EXIT_USAGE)

	// Non-reserved name is accepted
	testing.expect(t, app_cli_parse_new({"--name", "worker-1"}, &spec, &o))
	testing.expect_value(t, spec.name, "worker-1")
}

@(test)
test_dot_target_outside_session_fails_usage :: proc(t: ^testing.T) {
	old, had := os.lookup_env("TERM_SESSION_ID", context.allocator)
	os.unset_env("TERM_SESSION_ID")
	defer {
		if had do os.set_env("TERM_SESSION_ID", old)
		else do os.unset_env("TERM_SESSION_ID")
		delete(old)
	}

	cases := [?][]string{
		{".", "read"},
		{".", "send", "hello"},
		{".", "kill"},
		{".", "snapshot"},
		{".", "lease"},
		{".", "mouse", "click", "1", "1"},
		{".", "signal", "INT"},
		{".", "resize", "80x24"},
		{".", "cancel"},
	}
	for argv in cases {
		testing.expectf(t, app_cli_termctl(argv) == EXIT_USAGE, "%v outside $TERM_SESSION_ID must exit 2", argv)
	}
}

@(test)
test_session_dir_and_peer_path_traversal_rejected :: proc(t: ^testing.T) {
	bad_dirs := [?]string{
		"..",
		"../escape",
		"/tmp/../etc",
		"foo/../../bar",
		"dir\x00evil",
		"dir\nevil",
		"a\\..\\b",
	}
	for d in bad_dirs {
		testing.expectf(t, app_cli_termctl({"--session-dir", d, "ls"}) == EXIT_USAGE, "--session-dir %q must exit 2", d)
	}

	bad_peers := [?]string{
		"..",
		"../secret",
		"a/b",
		".",
		"peer\x00x",
	}
	for p in bad_peers {
		testing.expectf(t, app_cli_termctl({"--peer", p, "ls"}) == EXIT_USAGE, "--peer %q must exit 2", p)
	}
}

@(test)
test_ls_filters_empty_json_and_mutual_exclusion :: proc(t: ^testing.T) {
	e := testenv.isolate(t, "ls-filters")
	defer testenv.restore(&e)
	dir := fmt.tprintf("%s/sd", e.base)
	os.set_env(rt.SESSION_DIR_ENV, dir)
	os.set_env("XDG_CONFIG_HOME", fmt.tprintf("%s/cfg", e.base))
	os.unset_env(rt.PEER_ENV)

	// Valid empty modes
	ok_cases := [?][]string{
		{"ls"},
		{"ls", "--json"},
		{"ls", "--peer"},
		{"ls", "--peer", "--json"},
		{"ls", "--grant"},
		{"ls", "--grant", "--json"},
		{"ls", "--program"},
		{"ls", "--program", "--json"},
		{"ls", "--all"},
		{"ls", "--all", "--json"},
	}
	for argv in ok_cases {
		testing.expectf(t, app_cli_termctl(argv) == EXIT_OK, "%v: want 0", argv)
	}

	// Mutually exclusive filters & unknown flags -> exit 2
	bad_cases := [?][]string{
		{"ls", "--peer", "--grant"},
		{"ls", "--program", "--all"},
		{"ls", "--peer", "--all"},
		{"ls", "--bogus"},
	}
	for argv in bad_cases {
		testing.expectf(t, app_cli_termctl(argv) == EXIT_USAGE, "%v: want 2", argv)
	}

	// Peer pin discovery + JSON validity
	pin_path, pok := peer_pin_path("alpha")
	testing.expect(t, pok, "peer_pin_path")
	testing.expect(t, peer_pin_write(pin_path, "x25519:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE"), "peer_pin_write")
	peers, has_err := peer_collect_list(nil)
	testing.expect(t, !has_err, "valid 0600 pin has no error")
	testing.expect_value(t, len(peers), 1)
	testing.expect_value(t, peers[0].name, "alpha")
	testing.expect_value(t, peers[0].bridge, "inactive")
	testing.expect_value(t, peers[0].grant, "deny-all")
	json_txt := _peers_json_text(peers)
	parsed: []Peer_Ls_Row
	testing.expect(t, json.unmarshal_string(json_txt, &parsed, allocator = context.temp_allocator) == nil, "peers json parses")
	testing.expect_value(t, len(parsed), 1)
}

@(test)
test_docs_topics_and_install_lifecycle :: proc(t: ^testing.T) {
	// All 7 spec topics resolve cleanly
	for topic in DOCS_TOPICS {
		content, ok := docs_topic_content(topic)
		testing.expectf(t, ok && len(content) > 0, "topic %q has content", topic)
		testing.expectf(t, app_cli_docs({topic}) == EXIT_OK, "termctl docs %q exits 0", topic)
	}
	testing.expect_value(t, app_cli_docs({}), EXIT_OK)
	testing.expect_value(t, app_cli_docs({"--help"}), EXIT_OK)
	testing.expect_value(t, app_cli_docs({"bogus"}), EXIT_USAGE)
	testing.expect_value(t, app_cli_docs({"session", "extra"}), EXIT_USAGE)

	// Install, refresh, status, uninstall in isolated HOME
	e := testenv.isolate(t, "docs-install")
	defer testenv.restore(&e)
	fake_home := fmt.tprintf("%s/home", e.base)
	_ = os.make_directory_all(fmt.tprintf("%s/.claude", fake_home))
	os.set_env("HOME", fake_home)

	testing.expect_value(t, app_cli_docs({"install"}), EXIT_OK)
	skill_file, _ := filepath.join({fake_home, ".claude/skills/term/SKILL.md"}, context.temp_allocator)
	testing.expect(t, os.exists(skill_file), "SKILL.md created for detected host")
	data, rerr := os.read_entire_file(skill_file, context.temp_allocator)
	testing.expect(t, rerr == nil && strings.contains(string(data), "termctl <id|name|.>"), "docs content uses new syntax")

	// Simulate outdated file -> app_docs_refresh updates it
	_ = os.write_entire_file(skill_file, transmute([]u8)string("old"))
	app_docs_refresh(fake_home)
	refreshed, _ := os.read_entire_file(skill_file, context.temp_allocator)
	testing.expect_value(t, string(refreshed), TERM_DOCS_SKILL_CONTENT)

	testing.expect_value(t, app_cli_docs({"status"}), EXIT_OK)
	testing.expect_value(t, app_cli_docs({"uninstall"}), EXIT_OK)
	testing.expect(t, !os.exists(skill_file), "SKILL.md removed by uninstall")
}

// A newer skill must survive a refresh by an older build: the GUI refreshes
// on every launch, and an old Term.app must not undo a newer termctl install.
@(test)
test_docs_refresh_keeps_newer_skill :: proc(t: ^testing.T) {
	e := testenv.isolate(t, "docs-newer")
	defer testenv.restore(&e)
	fake_home := fmt.tprintf("%s/home", e.base)
	skill_dir := fmt.tprintf("%s/.claude/skills/term", fake_home)
	_ = os.make_directory_all(skill_dir)
	skill_file := fmt.tprintf("%s/SKILL.md", skill_dir)

	newer := "newer skill\n<!-- term-docs-revision: 999999 -->\n"
	_ = os.write_entire_file(skill_file, transmute([]u8)newer)
	app_docs_refresh(fake_home)
	kept, _ := os.read_entire_file(skill_file, context.temp_allocator)
	testing.expect_value(t, string(kept), newer)

	// Same revision with other bytes is a local edit: refresh leaves it.
	edited := "edited\n" + TERM_DOCS_REVISION_MARK + "\n"
	_ = os.write_entire_file(skill_file, transmute([]u8)edited)
	app_docs_refresh(fake_home)
	kept, _ = os.read_entire_file(skill_file, context.temp_allocator)
	testing.expect_value(t, string(kept), edited)

	// No mark, a bad mark, or a lower revision is older: refreshed.
	for old in ([]string{"no mark", "<!-- term-docs-revision: x -->", "<!-- term-docs-revision: 0 -->"}) {
		_ = os.write_entire_file(skill_file, transmute([]u8)old)
		app_docs_refresh(fake_home)
		got, _ := os.read_entire_file(skill_file, context.temp_allocator)
		testing.expectf(t, string(got) == TERM_DOCS_SKILL_CONTENT, "%q was not refreshed", old)
	}
}

// Changing the skill without bumping TERM_DOCS_REVISION would let two builds
// with different skills both call theirs current. When this fails, bump
// TERM_DOCS_REVISION and set the hash below to the one printed.
@(test)
test_docs_skill_content_matches_revision :: proc(t: ^testing.T) {
	REVISION_HASHES :: [?]struct{rev: string, fnv: u64}{
		{"1", 0x63a10f7f6bb7b885},
		{"2", 0x86c0e4364c139a30},
		{"3", 0x531d98133b0ee843},
		{"4", 0xed230d5cda3a113f},
		{"5", 0xde478d47bff7bc5e},
		{"6", 0xf374a5c9f3a814d9},
		{"7", 0x3028101c19608299},
		{"8", 0x4eb1f672af8e3dd1},
	}
	got := hash.fnv64a(transmute([]u8)string(TERM_DOCS_SKILL_CONTENT))
	last := REVISION_HASHES[len(REVISION_HASHES) - 1]
	testing.expectf(t, last.rev == TERM_DOCS_REVISION, "add a row for revision %s", TERM_DOCS_REVISION)
	testing.expectf(t, last.fnv == got, "skill content changed (fnv64a 0x%x): bump TERM_DOCS_REVISION", got)
}
