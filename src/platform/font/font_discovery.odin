package platform_font

// Platform-Neutral Operating System Font Discovery
// Platform Font Subsystem (src/platform/font/*).
//
// Delegates OS font discovery (CoreText on macOS, Fontconfig on Linux,
// DirectWrite on Windows) to packages/text/core.

import "core:strings"
import tc "../../../packages/text/core"

Font_Style_Class :: enum {
	Mono,
	Sans,
}

@(private)
_to_core_class :: proc "contextless" (style: Font_Style_Class) -> tc.System_Font_Class {
	return .Sans if style == .Sans else .Mono
}

platform_query_os_default_font :: proc(style: Font_Style_Class = .Mono, allocator := context.temp_allocator) -> (path: string, ok: bool) {
	buf: [4096]u8
	m, found := tc.system_font_default(_to_core_class(style), buf[:])
	if !found do return "", false
	return strings.clone(m.path, allocator), true
}

platform_query_os_fixed_pitch_font :: proc(allocator := context.temp_allocator) -> (path: string, ok: bool) {
	return platform_query_os_default_font(.Mono, allocator)
}

platform_query_os_cascade_fonts :: proc(max_count: int, allocator := context.temp_allocator, style: Font_Style_Class = .Mono) -> []string {
	if max_count <= 0 do return nil
	matches := tc.system_font_cascade(_to_core_class(style), max_count, context.temp_allocator)
	if len(matches) == 0 do return nil
	results := make([dynamic]string, 0, len(matches), allocator)
	for m in matches {
		append(&results, strings.clone(m.path, allocator))
	}
	return results[:]
}

platform_query_font_by_name :: proc(name: string, allocator := context.temp_allocator) -> (path: string, ok: bool) {
	buf: [4096]u8
	m, found := tc.system_font_by_name(name, buf[:])
	if !found do return "", false
	return strings.clone(m.path, allocator), true
}

platform_query_font_for_codepoint :: proc(cp: u32, allocator := context.temp_allocator, style: Font_Style_Class = .Mono) -> (path: string, ok: bool) {
	buf: [4096]u8
	m, found := tc.system_font_for_codepoint(nil, rune(cp), _to_core_class(style), false, buf[:])
	if !found do return "", false
	return strings.clone(m.path, allocator), true
}
