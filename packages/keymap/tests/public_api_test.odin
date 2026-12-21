package keymap_tests

import "core:odin/tokenizer"
import "core:os"
import "core:strings"
import "core:testing"

// public_api_is_exactly_the_contract scans every non-test .odin file in
// packages/keymap and verifies that the set of exported top-level declarations
// matches the fixed contract list from spec "API publik" (rev 92) + K_* key
// constants + key_is_graphic + key_is_modifier + the types and constants those
// procedures require.
//
// Toolchain note: uses core:odin/tokenizer instead of core:odin/parser because
// in this Nix devShell, ODIN_ROOT is a symlinkJoin where
// core/odin/parser/file_tags.odin:7 uses a relative `import "../ast"` while
// parser.odin uses `import "core:odin/ast"`, which Odin rejects as a duplicate
// `package odin_ast`. Switch back to core:odin/parser once that toolchain issue
// is resolved.
@(test)
public_api_is_exactly_the_contract :: proc(t: ^testing.T) {
	EXPECTED := [?]string {
		// Types & constants required by the public procedures
		"MAX_SEQ",
		"Key",
		"Mod",
		"Mods",
		"Chord",
		"Sequence",
		"Command",
		"COMMAND_NONE",
		"Scope",
		"ROOT",
		"Source",
		"Target_Kind",
		"Platform",
		"Command_Info",
		"Binding_Spec",
		"Layer",
		"Key_Event",
		"Resolver",
		"Result_Kind",
		"Result",
		"Severity",
		"Problem_Code",
		"Problem",
		"Parse_Error_Kind",
		"Parse_Error",
		"Config",
		"DEFAULT_CONFIG",
		"Keymap",

		// Key constants (K_*)
		"K_UNKNOWN",
		"K_BACKSPACE",
		"K_TAB",
		"K_RETURN",
		"K_ENTER",
		"K_ESCAPE",
		"K_SPACE",
		"K_EXCLAIM",
		"K_DBLAPOSTROPHE",
		"K_HASH",
		"K_DOLLAR",
		"K_PERCENT",
		"K_AMPERSAND",
		"K_APOSTROPHE",
		"K_LEFTPAREN",
		"K_RIGHTPAREN",
		"K_ASTERISK",
		"K_PLUS",
		"K_COMMA",
		"K_MINUS",
		"K_PERIOD",
		"K_SLASH",
		"K_0",
		"K_1",
		"K_2",
		"K_3",
		"K_4",
		"K_5",
		"K_6",
		"K_7",
		"K_8",
		"K_9",
		"K_COLON",
		"K_SEMICOLON",
		"K_LESS",
		"K_EQUALS",
		"K_GREATER",
		"K_QUESTION",
		"K_AT",
		"K_LEFTBRACKET",
		"K_BACKSLASH",
		"K_RIGHTBRACKET",
		"K_CARET",
		"K_UNDERSCORE",
		"K_GRAVE",
		"K_A",
		"K_B",
		"K_C",
		"K_D",
		"K_E",
		"K_F",
		"K_G",
		"K_H",
		"K_I",
		"K_J",
		"K_K",
		"K_L",
		"K_M",
		"K_N",
		"K_O",
		"K_P",
		"K_Q",
		"K_R",
		"K_S",
		"K_T",
		"K_U",
		"K_V",
		"K_W",
		"K_X",
		"K_Y",
		"K_Z",
		"K_LEFTBRACE",
		"K_PIPE",
		"K_RIGHTBRACE",
		"K_TILDE",
		"K_DELETE",
		"K_CAPSLOCK",
		"K_F1",
		"K_F2",
		"K_F3",
		"K_F4",
		"K_F5",
		"K_F6",
		"K_F7",
		"K_F8",
		"K_F9",
		"K_F10",
		"K_F11",
		"K_F12",
		"K_PRINTSCREEN",
		"K_SCROLLLOCK",
		"K_PAUSE",
		"K_INSERT",
		"K_HOME",
		"K_PAGEUP",
		"K_END",
		"K_PAGEDOWN",
		"K_RIGHT",
		"K_LEFT",
		"K_DOWN",
		"K_UP",
		"K_NUMLOCKCLEAR",
		"K_KP_DIVIDE",
		"K_KP_MULTIPLY",
		"K_KP_MINUS",
		"K_KP_PLUS",
		"K_KP_ENTER",
		"K_KP_1",
		"K_KP_2",
		"K_KP_3",
		"K_KP_4",
		"K_KP_5",
		"K_KP_6",
		"K_KP_7",
		"K_KP_8",
		"K_KP_9",
		"K_KP_0",
		"K_KP_PERIOD",
		"K_APPLICATION",
		"K_KP_EQUALS",
		"K_F13",
		"K_F14",
		"K_F15",
		"K_F16",
		"K_F17",
		"K_F18",
		"K_F19",
		"K_F20",
		"K_F21",
		"K_F22",
		"K_F23",
		"K_F24",
		"K_MENU",
		"K_LCTRL",
		"K_LSHIFT",
		"K_LALT",
		"K_LGUI",
		"K_RCTRL",
		"K_RSHIFT",
		"K_RALT",
		"K_RGUI",
		"K_MODE",
		"K_LEFT_TAB",
		"K_LEVEL5_SHIFT",
		"K_MULTI_KEY_COMPOSE",
		"K_LMETA",
		"K_RMETA",
		"K_LHYPER",
		"K_RHYPER",

		// Public procedures
		"key_is_graphic",
		"key_is_modifier",
		"keymap_init",
		"keymap_destroy",
		"command_register",
		"command_registered",
		"scope_register",
		"command_lookup",
		"scope_lookup",
		"keymap_problems",
		"keymap_ready",
		"keymap_build",
		"resolve",
		"resolver_reset",
		"chord_parse",
		"sequence_format",
		"bindings_of",
	}

	root, _ := os.split_path(strings.trim_right(#directory, "/"))
	entries, err := os.read_all_directory_by_path(root, context.temp_allocator)
	testing.expect_value(t, err, nil)

	actual := make(map[string]bool, 256, context.temp_allocator)
	scanned_files := 0

	for e in entries {
		if e.type == .Directory do continue
		if !strings.has_suffix(e.name, ".odin") do continue
		if strings.has_suffix(e.name, "_test.odin") do continue

		data, rerr := os.read_entire_file(e.fullpath, context.temp_allocator)
		testing.expect_value(t, rerr, nil)

		scan_exported_decls(e.fullpath, string(data), &actual)
		scanned_files += 1
	}

	testing.expect(t, scanned_files >= 4, "expected at least 4 package source files")

	expected_map := make(map[string]bool, len(EXPECTED), context.temp_allocator)
	for name in EXPECTED {
		expected_map[name] = true
		if !actual[name] {
			testing.expectf(t, false, "missing expected public declaration: %s", name)
		}
	}

	for name in actual {
		if !expected_map[name] {
			testing.expectf(t, false, "unexpected public declaration: %s", name)
		}
	}
}

// Negative test: prove the scanner catches an unexpected public declaration
// and ignores private declarations across all Odin privacy forms.
@(test)
public_api_scanner_negative_and_privacy_forms :: proc(t: ^testing.T) {
	sample := `package demo

PUB_CONST :: 1
pub_var := 2
Pub_Type :: struct {
	inner_field: int,
}
pub_proc :: proc() {
	local_x := 10
	_ = local_x
}
pub_group :: proc { pub_proc }

@(private)
priv_pkg :: proc() {}

@(private = "file")
priv_file :: 42

@(private)
{
	priv_block_a :: 1
	priv_block_b :: proc() {}
}

EXTRA_LEAKED :: 99
`
	found := make(map[string]bool, 16, context.temp_allocator)
	scan_exported_decls("sample.odin", sample, &found)

	expected := [?]string{"PUB_CONST", "pub_var", "Pub_Type", "pub_proc", "pub_group"}
	expected_map := make(map[string]bool, 8, context.temp_allocator)
	for name in expected {
		expected_map[name] = true
		testing.expectf(t, found[name], "expected %s to be scanned as public", name)
	}

	extra_count := 0
	extra_name := ""
	for name in found {
		if !expected_map[name] {
			extra_count += 1
			extra_name = name
		}
	}
	testing.expect_value(t, extra_count, 1)
	testing.expect_value(t, extra_name, "EXTRA_LEAKED")

	// File-level #+private and #+private file hide all declarations in the file.
	priv_file_src := `#+private file
package demo
HIDDEN_CONST :: 1
hidden_proc :: proc() {}
`
	found_priv := make(map[string]bool, 4, context.temp_allocator)
	scan_exported_decls("priv.odin", priv_file_src, &found_priv)
	testing.expect_value(t, len(found_priv), 0)

	priv_pkg_src := `#+private
package demo
HIDDEN_PKG :: 2
`
	found_priv2 := make(map[string]bool, 4, context.temp_allocator)
	scan_exported_decls("priv2.odin", priv_pkg_src, &found_priv2)
	testing.expect_value(t, len(found_priv2), 0)
}

@(private = "file")
scan_exported_decls :: proc(fullpath: string, src: string, out: ^map[string]bool) {
	tok: tokenizer.Tokenizer
	tokenizer.init(&tok, src, fullpath)
	tok.flags += {.Insert_Semicolon}

	brace_depth := 0
	paren_depth := 0
	bracket_depth := 0

	// Stack of active attribute blocks `@(...) { ... }` with their brace depths.
	Attr_Block :: struct {
		depth:      int,
		is_private: bool,
	}
	attr_blocks: [16]Attr_Block
	attr_block_len := 0

	at_stmt_start := true
	pending_private := false
	just_saw_attr := false

	pending_idents: [16]string
	pending_ident_len := 0

	is_decl_level :: proc(brace_d, paren_d, bracket_d: int, blocks: []Attr_Block) -> bool {
		if paren_d != 0 || bracket_d != 0 do return false
		if brace_d == 0 do return true
		if len(blocks) > 0 && blocks[len(blocks) - 1].depth == brace_d do return true
		return false
	}

	in_private_block :: proc(blocks: []Attr_Block) -> bool {
		return len(blocks) > 0 && blocks[len(blocks) - 1].is_private
	}

	for {
		t := tokenizer.scan(&tok)
		if t.kind == .EOF do break

		if t.kind == .Comment do continue

		if t.kind == .File_Tag {
			tag := strings.trim_space(t.text)
			if strings.has_prefix(tag, "#+private") {
				rest := tag[len("#+private"):]
				if len(rest) == 0 || rest[0] == ' ' || rest[0] == '\t' {
					return
				}
			}
			continue
		}

		decl_level := is_decl_level(brace_depth, paren_depth, bracket_depth, attr_blocks[:attr_block_len])

		if decl_level && at_stmt_start {
			if t.kind == .Semicolon {
				pending_ident_len = 0
				continue
			}

			if t.kind == .At {
				is_priv := scan_attribute_is_private(&tok)
				if is_priv do pending_private = true
				just_saw_attr = true
				pending_ident_len = 0
				continue
			}

			if t.kind == .Open_Brace && just_saw_attr {
				brace_depth += 1
				if attr_block_len < len(attr_blocks) {
					attr_blocks[attr_block_len] = {
						depth      = brace_depth,
						is_private = pending_private || in_private_block(attr_blocks[:attr_block_len]),
					}
					attr_block_len += 1
				}
				pending_private = false
				just_saw_attr = false
				pending_ident_len = 0
				at_stmt_start = true
				continue
			}

			if t.kind == .Close_Brace && attr_block_len > 0 && attr_blocks[attr_block_len - 1].depth == brace_depth {
				attr_block_len -= 1
				brace_depth -= 1
				pending_private = false
				just_saw_attr = false
				pending_ident_len = 0
				at_stmt_start = true
				continue
			}

			if t.kind == .Ident {
				if pending_ident_len < len(pending_idents) {
					pending_idents[pending_ident_len] = t.text
					pending_ident_len += 1
				}
				continue
			}

			if t.kind == .Comma && pending_ident_len > 0 {
				continue
			}

			if t.kind == .Colon && pending_ident_len > 0 {
				if !pending_private && !in_private_block(attr_blocks[:attr_block_len]) {
					for i in 0 ..< pending_ident_len {
						out[pending_idents[i]] = true
					}
				}
				pending_ident_len = 0
				pending_private = false
				just_saw_attr = false
				at_stmt_start = false
				continue
			}

			// Any other statement at top level (package, import, foreign, when, etc.).
			pending_ident_len = 0
			pending_private = false
			just_saw_attr = false
			at_stmt_start = false
		}

		// Track nesting depth while skipping the body/RHS of a top-level item.
		#partial switch t.kind {
		case .Open_Brace:
			brace_depth += 1
		case .Close_Brace:
			if attr_block_len > 0 && attr_blocks[attr_block_len - 1].depth == brace_depth && paren_depth == 0 && bracket_depth == 0 {
				attr_block_len -= 1
				at_stmt_start = true
			}
			if brace_depth > 0 do brace_depth -= 1
		case .Open_Paren:
			paren_depth += 1
		case .Close_Paren:
			if paren_depth > 0 do paren_depth -= 1
		case .Open_Bracket:
			bracket_depth += 1
		case .Close_Bracket:
			if bracket_depth > 0 do bracket_depth -= 1
		case .Semicolon:
			if is_decl_level(brace_depth, paren_depth, bracket_depth, attr_blocks[:attr_block_len]) {
				at_stmt_start = true
			}
		}
	}
}

@(private = "file")
scan_attribute_is_private :: proc(tok: ^tokenizer.Tokenizer) -> bool {
	t := tokenizer.scan(tok)
	if t.kind == .Ident {
		return t.text == "private"
	}
	if t.kind != .Open_Paren {
		return false
	}
	depth := 1
	found_private := false
	for depth > 0 {
		nt := tokenizer.scan(tok)
		if nt.kind == .EOF do break
		#partial switch nt.kind {
		case .Open_Paren:
			depth += 1
		case .Close_Paren:
			depth -= 1
		case .Ident:
			if depth == 1 && nt.text == "private" {
				found_private = true
			}
		}
	}
	return found_private
}
