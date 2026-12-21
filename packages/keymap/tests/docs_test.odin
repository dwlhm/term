package keymap_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

// api_md_matches_golden_public_api verifies that packages/keymap/API.md
// documents every public declaration in PUBLIC_API_GOLDEN and no extra symbols.
@(test)
api_md_matches_golden_public_api :: proc(t: ^testing.T) {
	root, _ := os.split_path(strings.trim_right(#directory, "/"))
	api_path := fmt.tprintf("%s/API.md", root)
	data, err := os.read_entire_file(api_path, context.temp_allocator)
	testing.expect_value(t, err, nil)

	documented := make(map[string]bool, len(PUBLIC_API_GOLDEN), context.temp_allocator)
	src := string(data)
	for line in strings.split_lines_iterator(&src) {
		trimmed := strings.trim_space(line)
		name := ""
		if strings.has_prefix(trimmed, "### `") {
			rest := trimmed[len("### `"):]
			if end := strings.index_byte(rest, '`'); end > 0 {
				name = rest[:end]
			}
		} else if strings.has_prefix(trimmed, "| `K_") {
			rest := trimmed[len("| `"):]
			if end := strings.index_byte(rest, '`'); end > 0 {
				name = rest[:end]
			}
		}
		if len(name) == 0 do continue
		if documented[name] {
			testing.expectf(t, false, "API.md documents %q more than once", name)
		}
		documented[name] = true
	}

	golden := make(map[string]bool, len(PUBLIC_API_GOLDEN), context.temp_allocator)
	for name in PUBLIC_API_GOLDEN {
		golden[name] = true
		if !documented[name] {
			testing.expectf(t, false, "API.md is missing public symbol %q", name)
		}
	}

	for name in documented {
		if !golden[name] {
			testing.expectf(t, false, "API.md documents unknown symbol %q not in PUBLIC_API_GOLDEN", name)
		}
	}
}

// readme_odin_blocks_match_snippets verifies that every ```odin code block in
// packages/keymap/README.md is backed by a real compilable file under
// packages/keymap/examples/snippets/ and matches it byte-for-byte, and that no
// snippet file is left unreferenced.
@(test)
readme_odin_blocks_match_snippets :: proc(t: ^testing.T) {
	root, _ := os.split_path(strings.trim_right(#directory, "/"))
	readme_path := fmt.tprintf("%s/README.md", root)
	data, err := os.read_entire_file(readme_path, context.temp_allocator)
	testing.expect_value(t, err, nil)

	referenced := make(map[string]bool, 8, context.temp_allocator)
	src := string(data)
	lines := strings.split_lines(src, context.temp_allocator)

	pending_snippet := ""
	block_count := 0
	i := 0
	for i < len(lines) {
		trimmed := strings.trim_space(lines[i])
		if strings.has_prefix(trimmed, "<!-- snippet:") && strings.has_suffix(trimmed, "-->") {
			inner := trimmed[len("<!-- snippet:") : len(trimmed) - len("-->")]
			pending_snippet = strings.trim_space(inner)
			i += 1
			continue
		}

		if trimmed == "```odin" {
			block_count += 1
			testing.expectf(
				t,
				len(pending_snippet) > 0,
				"README.md line %d: ```odin block must be preceded by <!-- snippet: examples/snippets/... -->",
				i + 1,
			)
			snippet_rel := pending_snippet
			pending_snippet = ""

			i += 1
			block_start := i
			for i < len(lines) && strings.trim_space(lines[i]) != "```" {
				i += 1
			}
			testing.expectf(t, i < len(lines), "README.md: unclosed ```odin block starting at line %d", block_start + 1)

			block_body := strings.join(lines[block_start:i], "\n", context.temp_allocator)
			if len(snippet_rel) > 0 {
				testing.expectf(
					t,
					strings.has_prefix(snippet_rel, "examples/snippets/"),
					"README.md snippet %q must live under examples/snippets/",
					snippet_rel,
				)
				snippet_full := fmt.tprintf("%s/%s", root, snippet_rel)
				referenced[snippet_rel] = true

				sdata, serr := os.read_entire_file(snippet_full, context.temp_allocator)
				testing.expectf(t, serr == nil, "failed to read snippet %s: %v", snippet_full, serr)
				if serr == nil {
					expected := strings.trim_right(string(sdata), "\n")
					testing.expectf(
						t,
						block_body == expected,
						"README.md ```odin block for %s drifted from snippet file",
						snippet_rel,
					)
				}
			}
			i += 1
			continue
		}

		if len(trimmed) > 0 {
			pending_snippet = ""
		}
		i += 1
	}

	testing.expect(t, block_count >= 1, "expected at least one ```odin snippet in README.md")

	// Verify no orphan .odin snippet files exist under examples/snippets/.
	snippets_root := fmt.tprintf("%s/examples/snippets", root)
	snippet_files: [dynamic]string
	snippet_files.allocator = context.temp_allocator
	collect_snippet_files(snippets_root, &snippet_files)
	testing.expect(t, len(snippet_files) >= 1, "expected snippet files under examples/snippets/")

	prefix := fmt.tprintf("%s/", root)
	for full in snippet_files {
		rel := strings.trim_prefix(full, prefix)
		testing.expectf(t, referenced[rel], "snippet file %s is not referenced in README.md", rel)
	}
}

@(private = "file")
collect_snippet_files :: proc(dir: string, out: ^[dynamic]string) {
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil do return
	for e in entries {
		if e.type == .Directory {
			collect_snippet_files(e.fullpath, out)
		} else if strings.has_suffix(e.name, ".odin") {
			append(out, e.fullpath)
		}
	}
}
