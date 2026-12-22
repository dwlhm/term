package text_core_fonttest

// text/core engine for unicode-org/text-rendering-tests (scripts/conformance/
// text_rendering_tests.py drives it). It speaks the suite's fonttest command
// line and writes the same SVG as the suite's FreeStack engine, so the suite's
// own comparison (check.py, svgutil.py) judges text/core's output:
//
//   fonttest --engine=TextCore --font=F --testcase=ID [--render=TEXT] [--variation=SPEC]
//   fonttest --engine=TextCore --version
//
// Everything below follows the suite at commit 26cfb96d094befc3c8b08228577bf400b04b83a1:
//   - size 1000 (src/fonttest/test_harness.cpp:90 "const double fontSize = 1000.0;"),
//     set as FT_Set_Char_Size(face, size*64, size*64, 0, 0) (freestack_font.cpp:59-60);
//   - one <symbol id="ID.NAME" overflow="visible"> per distinct glyph id, NAME from
//     FT_Get_Glyph_Name or "gid%u" (freestack_line.cpp:66-103), the path from
//     FT_LOAD_NO_HINTING|FT_LOAD_NO_BITMAP outlines (freestack_line.cpp:81-82,
//     freestack_path.cpp:36-112);
//   - one <use> per glyph at lround(pen + offset) (freestack_line.cpp:105-119);
//   - viewBox "0 lround(descender) lround(advance) lround(ascender - descender)"
//     with the face's design ascender/descender scaled to the size
//     (freestack_line.cpp:54-59, 127-131).
//
// The glyphs, their order and their positions are text/core's: shape_line on
// one font with no fallback chain. text/core has no variation-axis or language
// parameter, so --variation and --textLanguage are refused (exit 2) rather than
// ignored.

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import tc ".."
import "../ffi"

ENGINE_NAME :: "TextCore"
FONT_SIZE :: 1000.0
EXIT_REFUSED :: 2
GLYPH_NAME_MAX :: 512

main :: proc() {
	args := os.args[1:]
	engine, _ := option(args, "--engine=")
	if engine != ENGINE_NAME {
		fail("usage: fonttest --engine=%s --font=PATH --testcase=ID [--render=TEXT]", ENGINE_NAME)
	}
	if _, ok := option(args, "--version"); ok {
		print_version()
		return
	}
	if v, ok := option(args, "--variation="); ok && len(v) > 0 {
		fmt.eprintfln("fonttest: text/core has no font variation API; cannot apply --variation=%s", v)
		os.exit(EXIT_REFUSED)
	}
	if v, ok := option(args, "--textLanguage="); ok && len(v) > 0 {
		fmt.eprintfln("fonttest: text/core has no language parameter; cannot apply --textLanguage=%s", v)
		os.exit(EXIT_REFUSED)
	}
	font_path, has_font := option(args, "--font=")
	if !has_font || len(font_path) == 0 do fail("fonttest: --font= is required")
	testcase, _ := option(args, "--testcase=")
	text, _ := option(args, "--render=")

	svg := render_svg(font_path, testcase, text)
	os.write_string(os.stdout, svg)
}

// option returns the rest of the first argument that starts with flag, as the
// suite's TestHarness::GetOption/HasOption do (test_harness.cpp:97-113).
option :: proc(args: []string, flag: string) -> (string, bool) {
	for a in args {
		if strings.has_prefix(a, flag) do return a[len(flag):], true
	}
	return "", false
}

fail :: proc(format: string, args: ..any) -> ! {
	fmt.eprintfln(format, ..args)
	os.exit(1)
}

print_version :: proc() {
	lib: ffi.FT_Library
	if ffi.FT_Init_FreeType(&lib) != 0 do fail("fonttest: FT_Init_FreeType failed")
	defer ffi.FT_Done_FreeType(lib)
	major, minor, patch: ffi.FT_Int
	ffi.FT_Library_Version(lib, &major, &minor, &patch)
	fmt.printfln("HarfBuzz/%s FreeType/%d.%d.%d", ffi.hb_version_string(), major, minor, patch)
}

render_svg :: proc(font_path, testcase, text: string) -> string {
	lib: tc.Library
	if err := tc.library_init(&lib); err != .None do fail("fonttest: library_init: %v", err)
	defer tc.library_destroy(&lib)
	face, load_err := tc.face_load(&lib, font_path)
	if load_err != .None do fail("fonttest: face_load %s: %v", font_path, load_err)

	line := shape(&lib, text, tc.Style{face = face, size_px = FONT_SIZE})
	for g in line.glyphs {
		// No fallback chain: every glyph must come from the test font.
		if g.face != face do fail("fonttest: glyph %d came from face %d, not the test font", g.glyph_id, g.face)
	}

	outlines := Outline_Face{}
	outlines_open(&outlines, font_path)
	defer outlines_close(&outlines)

	ft := outlines.face
	upem := f64(ft.units_per_EM)
	if upem <= 0 do fail("fonttest: %s has units_per_EM 0", font_path)
	ascender := FONT_SIZE * f64(ft.ascender) / upem
	descender := FONT_SIZE * f64(ft.descender) / upem

	symbols := strings.builder_make()
	names := make(map[u32]string)
	for g in line.glyphs {
		if g.glyph_id in names do continue
		name := glyph_name(ft, g.glyph_id)
		names[g.glyph_id] = name
		fmt.sbprintf(&symbols, "  <symbol id=\"%s.%s\" overflow=\"visible\"><path d=\"%s\"/></symbol>\n",
			testcase, name, glyph_path(ft, g.glyph_id))
	}

	uses := strings.builder_make()
	for g in line.glyphs {
		fmt.sbprintf(&uses, "  <use xlink:href=\"#%s.%s\" x=\"%d\" y=\"%d\"/>\n",
			testcase, names[g.glyph_id], lround(f64(g.x)), lround(f64(g.y)))
	}

	out := strings.builder_make()
	strings.write_string(&out,
		"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" +
		"<svg version=\"1.1\"\n" +
		"    xmlns=\"http://www.w3.org/2000/svg\"\n" +
		"    xmlns:xlink=\"http://www.w3.org/1999/xlink\"\n" +
		"    viewBox=\"")
	fmt.sbprintf(&out, "%d %d %d %d", 0, lround(descender), lround(f64(line.width)), lround(ascender - descender))
	strings.write_string(&out, "\">\n")
	strings.write_string(&out, strings.to_string(symbols))
	strings.write_string(&out, strings.to_string(uses))
	strings.write_string(&out, "</svg>\n")
	return strings.to_string(out)
}

// shape runs shape_line with buffers that grow until they fit: shaping can
// make more glyphs than code points (decomposition, AAT insertion).
shape :: proc(lib: ^tc.Library, text: string, style: tc.Style) -> tc.Line {
	n := max(64, 4 * len(text))
	for {
		glyphs := make([]tc.Glyph, n)
		carets := make([]f32, len(text) + 1)
		line, err := tc.shape_line(lib, text, style, glyphs, carets)
		switch err {
		case .None:
			return line
		case .Capacity:
			if n > 1 << 24 do fail("fonttest: shape_line needs more than %d glyphs", n)
			delete(glyphs)
			delete(carets)
			n *= 2
		case .Invalid_Argument, .Init_Failed, .File_Not_Found, .Invalid_Font, .Unsupported:
			fail("fonttest: shape_line: %v", err)
		}
	}
}

// lround is C lround: halfway cases away from zero (core:math round is Go's
// math.Round, which rounds half away from zero).
lround :: proc(x: f64) -> i64 {
	return i64(math.round(x))
}

// Outline_Face is a FreeType face of the test font, opened apart from
// text/core's, that draws the outlines of the glyph ids text/core chose.
Outline_Face :: struct {
	lib:  ffi.FT_Library,
	face: ffi.FT_Face,
}

outlines_open :: proc(o: ^Outline_Face, path: string) {
	if ffi.FT_Init_FreeType(&o.lib) != 0 do fail("fonttest: FT_Init_FreeType failed")
	cpath := strings.clone_to_cstring(path)
	defer delete(cpath)
	if ffi.FT_New_Face(o.lib, cpath, 0, &o.face) != 0 || o.face == nil {
		fail("fonttest: FT_New_Face %s failed", path)
	}
	// freestack_font.cpp:59: static_cast<FT_Fixed>(size * 64 + 0.5) == 64000.
	size := ffi.FT_F26Dot6(FONT_SIZE * 64)
	if err := ffi.FT_Set_Char_Size(o.face, size, size, 0, 0); err != 0 {
		fail("fonttest: FT_Set_Char_Size failed: %d", err)
	}
}

outlines_close :: proc(o: ^Outline_Face) {
	if o.face != nil do ffi.FT_Done_Face(o.face)
	if o.lib != nil do ffi.FT_Done_FreeType(o.lib)
	o^ = {}
}

glyph_name :: proc(face: ffi.FT_Face, gid: u32) -> string {
	buf: [GLYPH_NAME_MAX]u8
	err := ffi.FT_Get_Glyph_Name(face, ffi.FT_UInt(gid), raw_data(buf[:]), GLYPH_NAME_MAX)
	name := string(cstring(raw_data(buf[:])))
	if err != 0 || len(name) == 0 do return fmt.aprintf("gid%d", gid)
	return strings.clone(name)
}

// Path_Writer replays the suite's FreeTypePathConverter (freestack_path.cpp:36-112):
// coordinates are 26.6 values divided by 64 with C's truncating division, a
// line back to the contour's start closes it with " Z".
Path_Writer :: struct {
	sb:     strings.Builder,
	start:  ffi.FT_Vector,
	closed: bool,
	ctx:    runtime.Context,
}

glyph_path :: proc(face: ffi.FT_Face, gid: u32) -> string {
	flags := i32(ffi.FT_LOAD_NO_HINTING | ffi.FT_LOAD_NO_BITMAP)
	if err := ffi.FT_Load_Glyph(face, ffi.FT_UInt(gid), flags); err != 0 {
		fail("fonttest: FT_Load_Glyph %d failed: %d", gid, err)
	}
	if face.glyph == nil do fail("fonttest: FT_Load_Glyph %d did not load a glyph", gid)

	w := Path_Writer{sb = strings.builder_make(), closed = true, ctx = context}
	funcs := ffi.FT_Outline_Funcs{
		move_to  = path_move_to,
		line_to  = path_line_to,
		conic_to = path_conic_to,
		cubic_to = path_cubic_to,
	}
	if err := ffi.FT_Outline_Decompose(&face.glyph.outline, &funcs, &w); err != 0 {
		fail("fonttest: FT_Outline_Decompose %d failed: %d", gid, err)
	}
	if !w.closed do strings.write_string(&w.sb, " Z")
	return strings.to_string(w.sb)
}

@(private = "file")
sep :: proc(w: ^Path_Writer) -> string {
	return "" if strings.builder_len(w.sb) == 0 else " "
}

@(private = "file")
path_move_to :: proc "c" (to: ^ffi.FT_Vector, user: rawptr) -> c.int {
	w := (^Path_Writer)(user)
	context = w.ctx
	w.start = to^
	if !w.closed do strings.write_string(&w.sb, " Z")
	fmt.sbprintf(&w.sb, "%sM%d,%d", sep(w), w.start.x / 64, w.start.y / 64)
	w.closed = false
	return 0
}

@(private = "file")
path_line_to :: proc "c" (to: ^ffi.FT_Vector, user: rawptr) -> c.int {
	w := (^Path_Writer)(user)
	context = w.ctx
	if to.x == w.start.x && to.y == w.start.y {
		strings.write_string(&w.sb, " Z")
		w.closed = true
		return 0
	}
	fmt.sbprintf(&w.sb, "%sL%d,%d", sep(w), to.x / 64, to.y / 64)
	w.closed = false
	return 0
}

@(private = "file")
path_conic_to :: proc "c" (control, to: ^ffi.FT_Vector, user: rawptr) -> c.int {
	w := (^Path_Writer)(user)
	context = w.ctx
	fmt.sbprintf(&w.sb, "%sQ%d,%d %d,%d", sep(w), control.x / 64, control.y / 64, to.x / 64, to.y / 64)
	w.closed = false
	return 0
}

@(private = "file")
path_cubic_to :: proc "c" (control1, control2, to: ^ffi.FT_Vector, user: rawptr) -> c.int {
	w := (^Path_Writer)(user)
	context = w.ctx
	fmt.sbprintf(&w.sb, "%sC%d,%d %d,%d %d,%d", sep(w),
		control1.x / 64, control1.y / 64, control2.x / 64, control2.y / 64, to.x / 64, to.y / 64)
	w.closed = false
	return 0
}
