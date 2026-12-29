package layer_boundary_tests

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"

// OS boundary and driver/adapter guards (specs/platform-adapters.md).
//
// Allowed OS-code locations:
//   - packages/**/driver/**
//   - packages/text/core/ffi/**
//   - src/adapters/**
//
// Everything else (including tests, examples, benches, harnesses) must not use:
//   - core:sys/* imports
//   - foreign import (except explicit permanent exceptions below)
//   - ODIN_OS / ODIN_OS_STRING
//   - #+build / //+build tags
//   - OS-suffixed filenames (including before _test)
//
// Additional invariants enforced across the entire tree:
//   - Regular imports with collections may use only base:, core:, vendor:.
//   - Non-test files in src/{app,features,platform,core} must not import src/adapters/**.
//   - Single-OS files in drivers/adapters/ffi require #+build <os>.
//   - Single-OS driver/adapter packages (and all-OS-suffixed packages such as host/)
//     require an untagged doc.odin.
//   - OS drivers/adapters must not import other OS drivers/adapters, host, or fake;
//     only contracts and posix.

@(private = "package")
OS_Violation_Kind :: enum {
	Core_Sys,
	Foreign_Import,
	Odin_OS,
	Odin_OS_String,
	Build_Tag,
	OS_Suffix,
}

@(private = "package")
OS_Violation_Set :: bit_set[OS_Violation_Kind]

@(private = "package")
OS_Allow_Entry :: struct {
	file:  string,
	kinds: OS_Violation_Set,
}

@(private = "file")
OS_Permanent_Exception :: struct {
	file:   string,
	kinds:  OS_Violation_Set,
	reason: string,
}

// Permanent exceptions documented per file with explicit justification.
@(private = "file")
OS_PERMANENT_EXCEPTIONS := [?]OS_Permanent_Exception{
	{
		file   = "src/platform/lua/lua.odin",
		kinds  = {.Foreign_Import},
		reason = "vendored third_party/lua-5.4.9 static archive (build/lua/liblua.a), identical on every OS",
	},
}

@(private = "file")
SCAN_ROOTS := [?]string{"src", "packages", "tests", "bench", "examples"}

@(private = "file")
ALLOWED_IMPORT_COLLECTIONS := [?]string{"base", "core", "vendor"}

// OS filename suffixes recognized by Odin (before .odin or _test.odin).
@(private = "file")
OS_FILE_SUFFIXES := [?]string{
	"darwin",
	"linux",
	"windows",
	"freebsd",
	"openbsd",
	"netbsd",
	"haiku",
	"wasi",
	"js",
	"orca",
	"freestanding",
	"essence",
	"unix",
}

@(private = "file")
Single_OS_Dir_Entry :: struct {
	dir_name: string,
	os_name:  string,
}

// Driver/adapter directory names that belong to a single OS.
@(private = "file")
SINGLE_OS_DRIVER_DIRS := [?]Single_OS_Dir_Entry{
	{"darwin", "darwin"},
	{"coretext", "darwin"},
	{"linux", "linux"},
	{"fontconfig", "linux"},
	{"windows", "windows"},
	{"dwrite", "windows"},
	{"freebsd", "freebsd"},
	{"openbsd", "openbsd"},
	{"netbsd", "netbsd"},
	{"haiku", "haiku"},
}

@(private = "package")
Guard_Violation_Kind :: enum {
	OS_Core_Sys,
	OS_Foreign_Import,
	OS_Odin_OS,
	OS_Odin_OS_String,
	OS_Build_Tag,
	OS_Suffix,
	Stale_Allowlist,
	Forbidden_Collection,
	Forbidden_Adapter_Import,
	Driver_Missing_Build_Tag,
	Driver_Missing_Doc_Odin,
	Driver_Tagged_Doc_Odin,
	Driver_Cross_OS_Import,
}

@(private = "package")
Guard_Violation :: struct {
	kind:    Guard_Violation_Kind,
	file:    string,
	line_no: int,
	detail:  string,
}

@(private = "package")
Import_Decl :: struct {
	path:    string,
	line_no: int,
}

@(private = "package")
Build_Tag :: struct {
	raw:     string,
	line_no: int,
}

@(private = "package")
Scan_Result :: struct {
	imports:            [dynamic]Import_Decl,
	build_tags:         [dynamic]Build_Tag,
	has_foreign_import: bool,
	foreign_line:       int,
	has_odin_os:        bool,
	odin_os_line:       int,
	has_odin_os_string: bool,
	odin_os_str_line:   int,
}

@(private = "file")
_is_ident_start :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_'
}

@(private = "file")
_is_ident_cont :: proc(c: u8) -> bool {
	return _is_ident_start(c) || (c >= '0' && c <= '9')
}

@(private = "file")
_is_build_tag_delim :: proc(src: string, idx: int) -> bool {
	if idx >= len(src) do return true
	c := src[idx]
	return c == ' ' || c == '\t' || c == '\r' || c == '\n'
}

// _scan_odin_source tokenizes an Odin source file while skipping comments,
// string literals, raw strings, and character literals.
@(private = "package")
_scan_odin_source :: proc(src: string, allocator := context.temp_allocator) -> Scan_Result {
	res := Scan_Result{
		imports    = make([dynamic]Import_Decl, allocator),
		build_tags = make([dynamic]Build_Tag, allocator),
	}

	i := 0
	n := len(src)
	line_no := 1
	at_line_start := true
	prev_ident := ""
	expect_import_path := false
	saw_import_alias := false

	for i < n {
		c := src[i]

		if c == '\n' {
			line_no += 1
			at_line_start = true
			prev_ident = ""
			expect_import_path = false
			saw_import_alias = false
			i += 1
			continue
		}

		if c == ' ' || c == '\t' || c == '\r' {
			i += 1
			continue
		}

		// Build tags: #+build ... or //+build ... at start of a line.
		if at_line_start && c == '#' && i + 7 <= n && src[i:i + 7] == "#+build" && _is_build_tag_delim(src, i + 7) {
			j := i + 7
			for j < n && src[j] != '\n' {
				j += 1
			}
			tag_text := strings.trim_space(src[i + 7:j])
			append(&res.build_tags, Build_Tag{raw = tag_text, line_no = line_no})
			at_line_start = false
			prev_ident = ""
			expect_import_path = false
			i = j
			continue
		}
		if at_line_start && c == '/' && i + 8 <= n && src[i:i + 8] == "//+build" && _is_build_tag_delim(src, i + 8) {
			j := i + 8
			for j < n && src[j] != '\n' {
				j += 1
			}
			tag_text := strings.trim_space(src[i + 8:j])
			append(&res.build_tags, Build_Tag{raw = tag_text, line_no = line_no})
			at_line_start = false
			prev_ident = ""
			expect_import_path = false
			i = j
			continue
		}

		// Line comment // ...
		if c == '/' && i + 1 < n && src[i + 1] == '/' {
			i += 2
			for i < n && src[i] != '\n' {
				i += 1
			}
			continue
		}

		// Nested block comment /* ... */
		if c == '/' && i + 1 < n && src[i + 1] == '*' {
			depth := 1
			i += 2
			for i < n && depth > 0 {
				if src[i] == '\n' {
					line_no += 1
					at_line_start = true
					i += 1
				} else if src[i] == '/' && i + 1 < n && src[i + 1] == '*' {
					depth += 1
					i += 2
				} else if src[i] == '*' && i + 1 < n && src[i + 1] == '/' {
					depth -= 1
					i += 2
				} else {
					i += 1
				}
			}
			continue
		}

		at_line_start = false

		// Normal string literal "..."
		if c == '"' {
			start := i + 1
			i += 1
			for i < n && src[i] != '"' {
				if src[i] == '\\' && i + 1 < n {
					i += 2
					continue
				}
				if src[i] == '\n' {
					line_no += 1
				}
				i += 1
			}
			end := i
			if i < n && src[i] == '"' {
				i += 1
			}
			if expect_import_path {
				append(&res.imports, Import_Decl{path = src[start:end], line_no = line_no})
				expect_import_path = false
				saw_import_alias = false
			}
			prev_ident = ""
			continue
		}

		// Raw string literal `...`
		if c == '`' {
			start := i + 1
			i += 1
			for i < n && src[i] != '`' {
				if src[i] == '\n' {
					line_no += 1
				}
				i += 1
			}
			end := i
			if i < n && src[i] == '`' {
				i += 1
			}
			if expect_import_path {
				append(&res.imports, Import_Decl{path = src[start:end], line_no = line_no})
				expect_import_path = false
				saw_import_alias = false
			}
			prev_ident = ""
			continue
		}

		// Character literal '...'
		if c == '\'' {
			i += 1
			for i < n && src[i] != '\'' && src[i] != '\n' {
				if src[i] == '\\' && i + 1 < n {
					i += 2
					continue
				}
				i += 1
			}
			if i < n && src[i] == '\'' {
				i += 1
			}
			prev_ident = ""
			expect_import_path = false
			continue
		}

		// Identifier
		if _is_ident_start(c) {
			start := i
			i += 1
			for i < n && _is_ident_cont(src[i]) {
				i += 1
			}
			ident := src[start:i]
			switch ident {
			case "ODIN_OS":
				res.has_odin_os = true
				if res.odin_os_line == 0 do res.odin_os_line = line_no
			case "ODIN_OS_STRING":
				res.has_odin_os_string = true
				if res.odin_os_str_line == 0 do res.odin_os_str_line = line_no
			case "import":
				if prev_ident == "foreign" {
					res.has_foreign_import = true
					if res.foreign_line == 0 do res.foreign_line = line_no
					expect_import_path = false
					saw_import_alias = false
				} else {
					expect_import_path = true
					saw_import_alias = false
				}
			case:
				if expect_import_path {
					if !saw_import_alias {
						saw_import_alias = true
					} else {
						expect_import_path = false
						saw_import_alias = false
					}
				}
			}
			prev_ident = ident
			continue
		}

		// Punctuation / numbers / directives
		prev_ident = ""
		expect_import_path = false
		saw_import_alias = false
		i += 1
	}

	return res
}

@(private = "file")
_filename_os_suffix :: proc(rel_file: string) -> (os_name: string, ok: bool) {
	base := filepath.base(rel_file)
	if !strings.has_suffix(base, ".odin") do return "", false
	stem := base[:len(base) - len(".odin")]
	if strings.has_suffix(stem, "_test") {
		stem = stem[:len(stem) - len("_test")]
	}
	for s in OS_FILE_SUFFIXES {
		suffix := fmt.tprintf("_%s", s)
		if strings.has_suffix(stem, suffix) && len(stem) > len(suffix) {
			return s, true
		}
	}
	return "", false
}

@(private = "file")
_is_allowed_os_location :: proc(rel_file: string) -> bool {
	if strings.has_prefix(rel_file, "src/adapters/") do return true
	if strings.has_prefix(rel_file, "packages/text/core/ffi/") do return true
	if strings.has_prefix(rel_file, "packages/") && strings.contains(rel_file, "/driver/") do return true
	return false
}

@(private = "file")
_is_test_file :: proc(rel_file: string) -> bool {
	if strings.has_suffix(rel_file, "_test.odin") do return true
	if strings.has_prefix(rel_file, "tests/") do return true
	if strings.has_prefix(rel_file, "src/tests/") do return true
	if strings.contains(rel_file, "/tests/") do return true
	return false
}

@(private = "file")
_is_non_adapter_src_layer :: proc(rel_file: string) -> bool {
	return strings.has_prefix(rel_file, "src/app/") ||
		strings.has_prefix(rel_file, "src/features/") ||
		strings.has_prefix(rel_file, "src/platform/") ||
		strings.has_prefix(rel_file, "src/core/")
}

@(private = "file")
_is_allowed_collection :: proc(col: string) -> bool {
	for c in ALLOWED_IMPORT_COLLECTIONS {
		if col == c do return true
	}
	return false
}

@(private = "file")
_permanent_exception_kinds :: proc(rel_file: string) -> OS_Violation_Set {
	for exc in OS_PERMANENT_EXCEPTIONS {
		if exc.file == rel_file do return exc.kinds
	}
	return {}
}

@(private = "file")
_walk_odin_files :: proc(dir, rel_prefix: string, out: ^[dynamic]string) {
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil do return
	for e in entries {
		if e.type == .Directory {
			if e.name == ".git" || e.name == "build" || e.name == "bin" || e.name == "third_party" do continue
			_walk_odin_files(
				fmt.tprintf("%s/%s", dir, e.name),
				fmt.tprintf("%s/%s", rel_prefix, e.name),
				out,
			)
			continue
		}
		if e.type != .Regular || !strings.has_suffix(e.name, ".odin") do continue
		append(out, fmt.tprintf("%s/%s", rel_prefix, e.name))
	}
}

@(private = "file")
_collect_repo_odin_files :: proc(repo_root: string) -> [dynamic]string {
	files := make([dynamic]string, context.temp_allocator)
	for root_dir in SCAN_ROOTS {
		full := fmt.tprintf("%s/%s", repo_root, root_dir)
		if !os.is_dir(full) do continue
		_walk_odin_files(full, root_dir, &files)
	}
	slice.sort(files[:])
	return files
}

@(private = "file")
_os_kind_to_guard_kind :: proc(k: OS_Violation_Kind) -> Guard_Violation_Kind {
	switch k {
	case .Core_Sys:       return .OS_Core_Sys
	case .Foreign_Import: return .OS_Foreign_Import
	case .Odin_OS:        return .OS_Odin_OS
	case .Odin_OS_String: return .OS_Odin_OS_String
	case .Build_Tag:      return .OS_Build_Tag
	case .OS_Suffix:      return .OS_Suffix
	}
	return .OS_Core_Sys
}

@(private = "file")
_os_violation_kinds_for_file :: proc(rel_file: string, scan: Scan_Result) -> (kinds: OS_Violation_Set, lines: [OS_Violation_Kind]int) {
	for imp in scan.imports {
		if strings.has_prefix(imp.path, "core:sys/") {
			kinds += {.Core_Sys}
			if lines[.Core_Sys] == 0 do lines[.Core_Sys] = imp.line_no
		}
	}
	if scan.has_foreign_import {
		kinds += {.Foreign_Import}
		lines[.Foreign_Import] = scan.foreign_line
	}
	if scan.has_odin_os {
		kinds += {.Odin_OS}
		lines[.Odin_OS] = scan.odin_os_line
	}
	if scan.has_odin_os_string {
		kinds += {.Odin_OS_String}
		lines[.Odin_OS_String] = scan.odin_os_str_line
	}
	if len(scan.build_tags) > 0 {
		kinds += {.Build_Tag}
		lines[.Build_Tag] = scan.build_tags[0].line_no
	}
	if _, has_suffix := _filename_os_suffix(rel_file); has_suffix {
		kinds += {.OS_Suffix}
		lines[.OS_Suffix] = 1
	}
	return
}

// _check_os_code_boundaries verifies:
//   1. No OS-specific code outside allowed OS locations (modulo permanent exceptions and allowlist).
//   2. No stale entries or stale violation kinds in allowlist.
//   3. No regular imports with collections outside base:, core:, vendor:.
//   4. No non-test code in src/{app,features,platform,core} importing src/adapters/**.
@(private = "package")
_check_os_code_boundaries :: proc(repo_root: string, allowlist: []OS_Allow_Entry) -> [dynamic]Guard_Violation {
	violations := make([dynamic]Guard_Violation, context.temp_allocator)
	files := _collect_repo_odin_files(repo_root)

	allow_idx := make(map[string]int, allocator = context.temp_allocator)
	seen_kinds := make([]OS_Violation_Set, len(allowlist), context.temp_allocator)
	for entry, idx in allowlist {
		allow_idx[entry.file] = idx
	}

	for rel_file in files {
		fullpath := fmt.tprintf("%s/%s", repo_root, rel_file)
		data, read_err := os.read_entire_file_from_path(fullpath, context.allocator)
		if read_err != nil {
			append(&violations, Guard_Violation{
				kind   = .OS_Core_Sys,
				file   = rel_file,
				detail = fmt.tprintf("failed to read file (%v)", read_err),
			})
			continue
		}
		defer delete(data)
		scan := _scan_odin_source(string(data), context.allocator)
		defer delete(scan.imports)
		defer delete(scan.build_tags)
		file_dir := filepath.dir(fullpath)

		// Collection check and src/adapters import boundary check.
		for imp in scan.imports {
			if colon := strings.index_byte(imp.path, ':'); colon >= 0 {
				col := imp.path[:colon]
				if !_is_allowed_collection(col) {
					append(&violations, Guard_Violation{
						kind    = .Forbidden_Collection,
						file    = rel_file,
						line_no = imp.line_no,
						detail  = fmt.tprintf("forbidden import collection %q (only base:, core:, vendor: allowed)", imp.path),
					})
				}
				continue
			}

			if _is_non_adapter_src_layer(rel_file) && !_is_test_file(rel_file) {
				resolved, _ := filepath.clean(fmt.tprintf("%s/%s", file_dir, imp.path), context.temp_allocator)
				target := _rel_from_root(repo_root, resolved)
				if _matches_prefix(target, "src/adapters") {
					append(&violations, Guard_Violation{
						kind    = .Forbidden_Adapter_Import,
						file    = rel_file,
						line_no = imp.line_no,
						detail  = fmt.tprintf("non-test file imports adapter/host package %q -> %s", imp.path, target),
					})
				}
			}
		}

		if _is_allowed_os_location(rel_file) do continue

		kinds, lines := _os_violation_kinds_for_file(rel_file, scan)
		kinds -= _permanent_exception_kinds(rel_file)
		if kinds == {} do continue

		allowed_kinds: OS_Violation_Set
		if idx, ok := allow_idx[rel_file]; ok {
			allowed_kinds = allowlist[idx].kinds
			seen_kinds[idx] |= (kinds & allowed_kinds)
		}

		unallowed := kinds - allowed_kinds
		for k in OS_Violation_Kind {
			if k in unallowed {
				append(&violations, Guard_Violation{
					kind    = _os_kind_to_guard_kind(k),
					file    = rel_file,
					line_no = lines[k],
					detail  = fmt.tprintf("forbidden OS construct %v outside driver/adapter", k),
				})
			}
		}
	}

	for entry, idx in allowlist {
		stale := entry.kinds - seen_kinds[idx]
		if stale != {} {
			append(&violations, Guard_Violation{
				kind   = .Stale_Allowlist,
				file   = entry.file,
				detail = fmt.tprintf("stale OS_ALLOWLIST entry/kinds %v (remove or narrow)", stale),
			})
		}
	}

	return violations
}

@(private = "file")
Driver_Role :: enum {
	None,
	Single_OS,
	Posix,
	Host,
	Fake,
	Ffi,
}

@(private = "file")
Driver_Info :: struct {
	role:    Driver_Role,
	os_name: string, // populated when role == .Single_OS
}

@(private = "file")
_lookup_single_os_dir :: proc(seg: string) -> (os_name: string, ok: bool) {
	for entry in SINGLE_OS_DRIVER_DIRS {
		if entry.dir_name == seg do return entry.os_name, true
	}
	return "", false
}

@(private = "file")
_classify_driver_path :: proc(rel_path: string) -> Driver_Info {
	if strings.has_prefix(rel_path, "packages/text/core/ffi") &&
	   (len(rel_path) == len("packages/text/core/ffi") || rel_path[len("packages/text/core/ffi")] == '/') {
		return Driver_Info{role = .Ffi}
	}

	sub := ""
	if strings.has_prefix(rel_path, "src/adapters/") {
		sub = rel_path[len("src/adapters/"):]
	} else if strings.has_prefix(rel_path, "packages/") {
		idx := strings.index(rel_path, "/driver/")
		if idx < 0 do return {}
		sub = rel_path[idx + len("/driver/"):]
	} else {
		return {}
	}

	slash := strings.index_byte(sub, '/')
	top := sub if slash < 0 else sub[:slash]
	if len(top) == 0 do return {}

	if os_name, ok := _lookup_single_os_dir(top); ok {
		return Driver_Info{role = .Single_OS, os_name = os_name}
	}
	switch top {
	case "posix":        return Driver_Info{role = .Posix}
	case "host":         return Driver_Info{role = .Host}
	case "fake", "null": return Driver_Info{role = .Fake}
	}
	return {}
}

// _has_single_os_build_tag checks that tags contain at least one unconditional
// single-OS build directive restricting compilation to expected_os (no comma OR
// and no negation on that term).
@(private = "file")
_has_single_os_build_tag :: proc(tags: []Build_Tag, expected_os: string) -> bool {
	for tag in tags {
		// Comma separates OR alternatives in Odin build tags; a single-OS file
		// must have a line without OR that names expected_os.
		if strings.contains_rune(tag.raw, ',') do continue
		fields := strings.fields(tag.raw, context.temp_allocator)
		for f in fields {
			if f == expected_os do return true
		}
	}
	return false
}

@(private = "file")
_driver_import_forbidden :: proc(src_info: Driver_Info, src_file: string, dst_info: Driver_Info) -> bool {
	if dst_info.role == .None || dst_info.role == .Ffi do return false
	switch src_info.role {
	case .None, .Ffi:
		return false
	case .Single_OS:
		if dst_info.role == .Posix do return false
		if dst_info.role == .Single_OS && dst_info.os_name == src_info.os_name do return false
		return true
	case .Posix:
		return dst_info.role != .Posix
	case .Fake:
		return dst_info.role != .Fake
	case .Host:
		if file_os, ok := _filename_os_suffix(src_file); ok {
			if dst_info.role == .Single_OS && dst_info.os_name != file_os do return true
		}
		return false
	}
	return false
}

// _check_driver_adapter_rules verifies internal invariants inside
// packages/**/driver/**, packages/text/core/ffi/**, and src/adapters/**:
//   1. Single-OS files (in single-OS dirs except doc.odin, or OS-suffixed files)
//      must carry #+build <os>.
//   2. Single-OS driver/adapter packages (and any driver/adapter/host package
//      whose .odin files are all OS-suffixed) must contain an untagged doc.odin.
//   3. OS drivers/adapters must not import other OS drivers/adapters, host, or fake.
@(private = "package")
_check_driver_adapter_rules :: proc(repo_root: string) -> [dynamic]Guard_Violation {
	violations := make([dynamic]Guard_Violation, context.temp_allocator)
	files := _collect_repo_odin_files(repo_root)

	Dir_Stats :: struct {
		info:              Driver_Info,
		has_doc_odin:      bool,
		has_non_suffixed:  bool,
		file_count:        int,
	}
	dir_stats := make(map[string]Dir_Stats, allocator = context.temp_allocator)

	for rel_file in files {
		if !_is_allowed_os_location(rel_file) do continue

		info := _classify_driver_path(rel_file)
		fullpath := fmt.tprintf("%s/%s", repo_root, rel_file)
		data, read_err := os.read_entire_file_from_path(fullpath, context.allocator)
		if read_err != nil {
			append(&violations, Guard_Violation{
				kind   = .Driver_Missing_Build_Tag,
				file   = rel_file,
				detail = fmt.tprintf("failed to read driver/adapter file (%v)", read_err),
			})
			continue
		}
		defer delete(data)
		scan := _scan_odin_source(string(data), context.allocator)
		defer delete(scan.imports)
		defer delete(scan.build_tags)
		base := filepath.base(rel_file)
		rel_dir := filepath.dir(rel_file)
		file_dir := filepath.dir(fullpath)
		file_os, has_file_os := _filename_os_suffix(rel_file)

		stats := dir_stats[rel_dir]
		stats.info = info
		stats.file_count += 1
		if base == "doc.odin" {
			stats.has_doc_odin = true
			if len(scan.build_tags) > 0 || len(scan.imports) > 0 || scan.has_foreign_import {
				append(&violations, Guard_Violation{
					kind    = .Driver_Tagged_Doc_Odin,
					file    = rel_file,
					line_no = scan.build_tags[0].line_no if len(scan.build_tags) > 0 else 1,
					detail  = "doc.odin must be an untagged package-only file (no #+build, no imports)",
				})
			}
		}
		if !has_file_os {
			stats.has_non_suffixed = true
		}
		dir_stats[rel_dir] = stats

		// Rule 1: #+build <os> required for single-OS files (except doc.odin).
		if base != "doc.odin" {
			expected_os := ""
			if info.role == .Single_OS {
				expected_os = info.os_name
			} else if has_file_os && file_os != "unix" {
				expected_os = file_os
			}
			if len(expected_os) > 0 && !_has_single_os_build_tag(scan.build_tags[:], expected_os) {
				append(&violations, Guard_Violation{
					kind    = .Driver_Missing_Build_Tag,
					file    = rel_file,
					line_no = 1,
					detail  = fmt.tprintf("single-OS driver/adapter file requires #+build %s", expected_os),
				})
			}
		}

		// Rule 3: No cross-OS driver/adapter imports.
		for imp in scan.imports {
			if strings.contains_rune(imp.path, ':') do continue
			resolved, _ := filepath.clean(fmt.tprintf("%s/%s", file_dir, imp.path), context.temp_allocator)
			target := _rel_from_root(repo_root, resolved)
			dst_info := _classify_driver_path(target)
			if _driver_import_forbidden(info, rel_file, dst_info) {
				append(&violations, Guard_Violation{
					kind    = .Driver_Cross_OS_Import,
					file    = rel_file,
					line_no = imp.line_no,
					detail  = fmt.tprintf("driver/adapter (%v %q) must not import %s (%v %q)", info.role, info.os_name, target, dst_info.role, dst_info.os_name),
				})
			}
		}
	}

	// Rule 2: doc.odin required for every single-OS driver/adapter package dir
	// and every driver/adapter/host dir whose files are all OS-suffixed.
	dirs := make([dynamic]string, 0, len(dir_stats), context.temp_allocator)
	for d in dir_stats {
		append(&dirs, d)
	}
	slice.sort(dirs[:])
	for d in dirs {
		st := dir_stats[d]
		if st.file_count == 0 do continue
		needs_doc := st.info.role == .Single_OS || (st.info.role != .Ffi && !st.has_non_suffixed)
		if needs_doc && !st.has_doc_odin {
			append(&violations, Guard_Violation{
				kind   = .Driver_Missing_Doc_Odin,
				file   = d,
				detail = "single-OS or all-OS-suffixed driver/adapter package requires untagged doc.odin",
			})
		}
	}

	return violations
}

// =========================================================================
// Live repository checks
// =========================================================================

@(test)
test_os_code_boundaries :: proc(t: ^testing.T) {
	repo_root, _ := filepath.clean(#directory + "/../..", context.temp_allocator)
	allow := OS_ALLOWLIST
	violations := _check_os_code_boundaries(repo_root, allow[:])
	for v in violations {
		testing.expectf(t, false, "[%v] %s:%d: %s", v.kind, v.file, v.line_no, v.detail)
	}
}

@(test)
test_driver_adapter_rules :: proc(t: ^testing.T) {
	repo_root, _ := filepath.clean(#directory + "/../..", context.temp_allocator)
	violations := _check_driver_adapter_rules(repo_root)
	for v in violations {
		testing.expectf(t, false, "[%v] %s:%d: %s", v.kind, v.file, v.line_no, v.detail)
	}
}

// =========================================================================
// Self-tests proving every guard catches its violation and accepts valid code
// =========================================================================

@(private = "file")
fixture_seq: int

@(private = "file")
_make_fixture :: proc(t: ^testing.T, label: string) -> string {
	tmp := os.get_env("TMPDIR", context.temp_allocator)
	if len(tmp) == 0 do tmp = "/tmp"
	seq := sync.atomic_add(&fixture_seq, 1)
	raw_root := fmt.tprintf("%s/term-guard-%d-%d-%s", tmp, os.get_pid(), seq, label)
	root, _ := filepath.clean(raw_root, context.temp_allocator)
	_ = os.remove_all(root)
	err := os.make_directory_all(root)
	testing.expectf(t, err == nil, "create fixture dir %s (%v)", root, err)
	return root
}

@(private = "file")
_write_fixture_file :: proc(t: ^testing.T, root, rel_path, content: string) {
	full := fmt.tprintf("%s/%s", root, rel_path)
	dir := filepath.dir(full)
	if !os.is_dir(dir) {
		err := os.make_directory_all(dir)
		testing.expectf(t, err == nil, "mkdir %s (%v)", dir, err)
	}
	werr := os.write_entire_file(full, transmute([]u8)content)
	testing.expectf(t, werr == nil, "write %s (%v)", full, werr)
}

@(private = "file")
_has_violation :: proc(vs: []Guard_Violation, kind: Guard_Violation_Kind, file: string) -> bool {
	for v in vs {
		if v.kind == kind && v.file == file do return true
	}
	return false
}

@(test)
test_guard_catches_core_sys :: proc(t: ^testing.T) {
	root := _make_fixture(t, "core-sys")
	defer _ = os.remove_all(root)

	_write_fixture_file(t, root, "src/features/demo/bad.odin", `package demo
import posix "core:sys/posix"
`)
	_write_fixture_file(t, root, "src/features/demo/ok.odin", `package demo
// import "core:sys/posix"
MSG :: "import \"core:sys/posix\""
`)

	vs := _check_os_code_boundaries(root, nil)
	testing.expect(t, len(vs) == 1, "expected exactly 1 core:sys violation")
	testing.expect(t, _has_violation(vs[:], .OS_Core_Sys, "src/features/demo/bad.odin"), "must catch core:sys import")
}

@(test)
test_guard_catches_foreign_import_and_permanent_exception :: proc(t: ^testing.T) {
	root := _make_fixture(t, "foreign-import")
	defer _ = os.remove_all(root)

	_write_fixture_file(t, root, "src/features/demo/bad.odin", `package demo
@(require) foreign import libc "system:c"
`)
	// Permanent exception on src/platform/lua/lua.odin allows foreign import only.
	_write_fixture_file(t, root, "src/platform/lua/lua.odin", `package platform_lua
foreign import lua "../../../build/lua/liblua.a"
`)
	vs := _check_os_code_boundaries(root, nil)
	testing.expect(t, len(vs) == 1, "expected only demo/bad.odin to fail")
	testing.expect(t, _has_violation(vs[:], .OS_Foreign_Import, "src/features/demo/bad.odin"), "must catch foreign import")

	// Adding ODIN_OS to lua.odin must still be caught.
	_write_fixture_file(t, root, "src/platform/lua/lua.odin", `package platform_lua
foreign import lua "../../../build/lua/liblua.a"
X :: ODIN_OS
`)
	vs2 := _check_os_code_boundaries(root, nil)
	testing.expect(t, _has_violation(vs2[:], .OS_Odin_OS, "src/platform/lua/lua.odin"), "permanent exception must not hide ODIN_OS")
}

@(test)
test_guard_catches_odin_os_and_odin_os_string :: proc(t: ^testing.T) {
	root := _make_fixture(t, "odin-os")
	defer _ = os.remove_all(root)

	_write_fixture_file(t, root, "packages/demo/a.odin", `package demo
X :: ODIN_OS
`)
	_write_fixture_file(t, root, "packages/demo/b.odin", `package demo
Y :: ODIN_OS_STRING
`)
	_write_fixture_file(t, root, "packages/demo/clean.odin", `package demo
// ODIN_OS and ODIN_OS_STRING in comments or strings are ignored.
/* nested /* ODIN_OS */ ODIN_OS_STRING */
S :: "ODIN_OS ODIN_OS_STRING"
R :: ` + "`ODIN_OS`" + `
MY_ODIN_OS :: 1
`)

	vs := _check_os_code_boundaries(root, nil)
	testing.expectf(t, len(vs) == 2, "expected 2 violations, got %d", len(vs))
	testing.expect(t, _has_violation(vs[:], .OS_Odin_OS, "packages/demo/a.odin"), "must catch ODIN_OS")
	testing.expect(t, _has_violation(vs[:], .OS_Odin_OS_String, "packages/demo/b.odin"), "must catch ODIN_OS_STRING")
}

@(test)
test_guard_catches_build_tag_and_os_suffix :: proc(t: ^testing.T) {
	root := _make_fixture(t, "build-suffix")
	defer _ = os.remove_all(root)

	_write_fixture_file(t, root, "src/app/term/tag.odin", `#+build darwin
package term
`)
	_write_fixture_file(t, root, "src/app/term/legacy_tag.odin", `//+build linux
package term
`)
	_write_fixture_file(t, root, "src/app/term/foo_darwin.odin", `package term
`)
	_write_fixture_file(t, root, "src/app/term/foo_linux_test.odin", `package term
`)

	vs := _check_os_code_boundaries(root, nil)
	testing.expectf(t, len(vs) == 4, "expected 4 violations, got %d", len(vs))
	testing.expect(t, _has_violation(vs[:], .OS_Build_Tag, "src/app/term/tag.odin"), "must catch #+build")
	testing.expect(t, _has_violation(vs[:], .OS_Build_Tag, "src/app/term/legacy_tag.odin"), "must catch //+build")
	testing.expect(t, _has_violation(vs[:], .OS_Suffix, "src/app/term/foo_darwin.odin"), "must catch _darwin.odin")
	testing.expect(t, _has_violation(vs[:], .OS_Suffix, "src/app/term/foo_linux_test.odin"), "must catch _linux_test.odin")
}

@(test)
test_guard_catches_stale_allowlist :: proc(t: ^testing.T) {
	root := _make_fixture(t, "stale-allowlist")
	defer _ = os.remove_all(root)

	_write_fixture_file(t, root, "src/features/demo/clean.odin", `package demo
`)
	_write_fixture_file(t, root, "src/features/demo/partial.odin", `package demo
X :: ODIN_OS
`)

	allow := [?]OS_Allow_Entry{
		{"src/features/demo/clean.odin", {.Core_Sys}},
		{"src/features/demo/partial.odin", {.Odin_OS, .Core_Sys}},
	}
	vs := _check_os_code_boundaries(root, allow[:])
	testing.expectf(t, len(vs) == 2, "expected 2 stale allowlist violations, got %d", len(vs))
	testing.expect(t, _has_violation(vs[:], .Stale_Allowlist, "src/features/demo/clean.odin"), "must flag stale file entry")
	testing.expect(t, _has_violation(vs[:], .Stale_Allowlist, "src/features/demo/partial.odin"), "must flag stale kind in entry")
}

@(test)
test_guard_catches_forbidden_collection :: proc(t: ^testing.T) {
	root := _make_fixture(t, "collection")
	defer _ = os.remove_all(root)

	_write_fixture_file(t, root, "src/features/demo/bad.odin", `package demo
import plat "platform:window"
`)
	_write_fixture_file(t, root, "src/features/demo/ok.odin", `package demo
import "base:runtime"
import "core:fmt"
import "vendor:sdl3"
`)
	_write_fixture_file(t, root, "src/adapters/darwin/ok.odin", `#+build darwin
package darwin_adapter
foreign import libc "system:System.framework"
`)

	vs := _check_os_code_boundaries(root, nil)
	testing.expectf(t, len(vs) == 1, "expected 1 collection violation, got %d", len(vs))
	testing.expect(t, _has_violation(vs[:], .Forbidden_Collection, "src/features/demo/bad.odin"), "must catch platform: collection")
}

@(test)
test_guard_catches_forbidden_host_import :: proc(t: ^testing.T) {
	root := _make_fixture(t, "host-import")
	defer _ = os.remove_all(root)

	_write_fixture_file(t, root, "src/features/demo/bad.odin", `package demo
import "../../adapters/host/headless"
`)
	_write_fixture_file(t, root, "src/app/term/bad.odin", `package term
import "../../adapters/host/gui"
`)
	_write_fixture_file(t, root, "src/cmd/termd/main.odin", `package termd
import "../../adapters/host/headless"
`)
	_write_fixture_file(t, root, "src/features/demo/ok_test.odin", `package demo
import "../../adapters/host/headless"
`)
	_write_fixture_file(t, root, "src/features/demo/tests/rig.odin", `package demo_tests
import "../../../adapters/host/headless"
`)
	_write_fixture_file(t, root, "tests/conformance/ok_test.odin", `package conformance
import "../../src/adapters/host/headless"
`)

	vs := _check_os_code_boundaries(root, nil)
	testing.expectf(t, len(vs) == 2, "expected 2 forbidden adapter import violations, got %d", len(vs))
	testing.expect(t, _has_violation(vs[:], .Forbidden_Adapter_Import, "src/features/demo/bad.odin"), "non-test feature must not import host")
	testing.expect(t, _has_violation(vs[:], .Forbidden_Adapter_Import, "src/app/term/bad.odin"), "non-test app must not import host")
}

@(test)
test_guard_catches_driver_missing_build_tag :: proc(t: ^testing.T) {
	root := _make_fixture(t, "driver-build-tag")
	defer _ = os.remove_all(root)

	// Missing #+build in single-OS adapter dir.
	_write_fixture_file(t, root, "src/adapters/linux/headless/doc.odin", "package linux_headless\n")
	_write_fixture_file(t, root, "src/adapters/linux/headless/impl.odin", "package linux_headless\n")

	// Wrong tag (#+build !darwin instead of #+build linux) in OS-suffixed host selector.
	_write_fixture_file(t, root, "packages/wait/driver/host/doc.odin", "package wait_host\n")
	_write_fixture_file(t, root, "packages/wait/driver/host/host_linux.odin", "#+build !darwin\npackage wait_host\n")

	// Valid darwin driver.
	_write_fixture_file(t, root, "packages/wait/driver/darwin/doc.odin", "package wait_darwin\n")
	_write_fixture_file(t, root, "packages/wait/driver/darwin/kqueue.odin", "#+build darwin\npackage wait_darwin\n")

	vs := _check_driver_adapter_rules(root)
	testing.expectf(t, len(vs) == 2, "expected 2 missing build tag violations, got %d", len(vs))
	testing.expect(t, _has_violation(vs[:], .Driver_Missing_Build_Tag, "src/adapters/linux/headless/impl.odin"), "must require #+build linux")
	testing.expect(t, _has_violation(vs[:], .Driver_Missing_Build_Tag, "packages/wait/driver/host/host_linux.odin"), "must require exact #+build linux")
}

@(test)
test_guard_catches_driver_doc_odin_rules :: proc(t: ^testing.T) {
	root := _make_fixture(t, "driver-doc")
	defer _ = os.remove_all(root)

	// Single-OS dir missing doc.odin.
	_write_fixture_file(t, root, "src/adapters/darwin/gui/menu.odin", "#+build darwin\npackage darwin_gui\n")

	// Single-OS dir with tagged doc.odin (forbidden).
	_write_fixture_file(t, root, "src/adapters/linux/gui/doc.odin", "#+build linux\npackage linux_gui\n")
	_write_fixture_file(t, root, "src/adapters/linux/gui/menu.odin", "#+build linux\npackage linux_gui\n")

	// All-OS-suffixed host dir missing doc.odin.
	_write_fixture_file(t, root, "src/adapters/host/headless/host_darwin.odin", "#+build darwin\npackage host_headless\n")
	_write_fixture_file(t, root, "src/adapters/host/headless/host_linux.odin", "#+build linux\npackage host_headless\n")

	vs := _check_driver_adapter_rules(root)
	testing.expectf(t, len(vs) == 3, "expected 3 doc.odin violations, got %d", len(vs))
	testing.expect(t, _has_violation(vs[:], .Driver_Missing_Doc_Odin, "src/adapters/darwin/gui"), "single-OS dir must require doc.odin")
	testing.expect(t, _has_violation(vs[:], .Driver_Tagged_Doc_Odin, "src/adapters/linux/gui/doc.odin"), "doc.odin must not be tagged")
	testing.expect(t, _has_violation(vs[:], .Driver_Missing_Doc_Odin, "src/adapters/host/headless"), "all-OS-suffixed host dir must require doc.odin")
}

@(test)
test_guard_catches_cross_os_driver_imports :: proc(t: ^testing.T) {
	root := _make_fixture(t, "driver-cross-os")
	defer _ = os.remove_all(root)

	// Valid: darwin importing posix and contract.
	_write_fixture_file(t, root, "src/adapters/darwin/headless/doc.odin", "package darwin_headless\n")
	_write_fixture_file(t, root, "src/adapters/darwin/headless/ok.odin", `#+build darwin
package darwin_headless
import "../../posix"
import "../../../platform/proc"
`)
	// Invalid: darwin importing linux.
	_write_fixture_file(t, root, "src/adapters/darwin/headless/bad.odin", `#+build darwin
package darwin_headless
import "../../linux/headless"
`)
	// Invalid: posix importing darwin.
	_write_fixture_file(t, root, "packages/wait/driver/posix/bad.odin", `package wait_posix
import "../darwin"
`)
	// Invalid: host_darwin importing linux.
	_write_fixture_file(t, root, "packages/wait/driver/host/doc.odin", "package wait_host\n")
	_write_fixture_file(t, root, "packages/wait/driver/host/host_darwin.odin", `#+build darwin
package wait_host
import "../linux"
`)

	vs := _check_driver_adapter_rules(root)
	testing.expectf(t, len(vs) == 3, "expected 3 cross-OS driver import violations, got %d", len(vs))
	testing.expect(t, _has_violation(vs[:], .Driver_Cross_OS_Import, "src/adapters/darwin/headless/bad.odin"), "darwin must not import linux")
	testing.expect(t, _has_violation(vs[:], .Driver_Cross_OS_Import, "packages/wait/driver/posix/bad.odin"), "posix must not import darwin")
	testing.expect(t, _has_violation(vs[:], .Driver_Cross_OS_Import, "packages/wait/driver/host/host_darwin.odin"), "host_darwin must not import linux")
}

@(test)
test_guard_headless_traverses_all_os_files :: proc(t: ^testing.T) {
	root := _make_fixture(t, "headless-all-os")
	defer _ = os.remove_all(root)

	// Headless binary imports host/headless.
	// host_darwin.odin is clean; host_linux.odin reaches linux/gui (must fail even on macOS!).
	_write_fixture_file(t, root, "src/cmd/termd/main.odin", `package termd
import "../../adapters/host/headless"
`)
	_write_fixture_file(t, root, "src/adapters/host/headless/doc.odin", "package host_headless\n")
	_write_fixture_file(t, root, "src/adapters/host/headless/host_darwin.odin", `#+build darwin
package host_headless
import "../../darwin/headless"
`)
	_write_fixture_file(t, root, "src/adapters/darwin/headless/doc.odin", "package darwin_headless\n")
	_write_fixture_file(t, root, "src/adapters/host/headless/host_linux.odin", `#+build linux
package host_headless
import "../../linux/headless"
`)
	_write_fixture_file(t, root, "src/adapters/linux/headless/doc.odin", "package linux_headless\n")
	_write_fixture_file(t, root, "src/adapters/linux/headless/bad.odin", `#+build linux
package linux_headless
import "../gui"
`)
	_write_fixture_file(t, root, "src/adapters/linux/gui/doc.odin", "package linux_gui\n")

	roots := [?]string{"src/cmd/termd"}
	vs := _check_headless_boundaries(root, roots[:])
	testing.expectf(t, len(vs) == 1, "expected 1 headless violation across non-host OS file, got %d (%v)", len(vs), vs)
	if len(vs) == 1 {
		testing.expect(t, strings.contains(vs[0], "src/adapters/linux/gui"), "must report linux/gui reachability")
	}
}
