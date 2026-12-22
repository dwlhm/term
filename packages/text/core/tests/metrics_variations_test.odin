package text_core_tests

// TC6: line metrics chosen per font (metrics.odin) and font variations
// (variations.odin).
//
// Fonts and the table values the expectations come from (read with fontTools
// 4.63.0, units per em in brackets):
//   TestShapeLana.ttf (unicode-org/text-rendering-tests 26cfb96, OFL) [2048]:
//     fsSelection bit 7 set; sTypo 1556/-1600/410, hhea 2439/-1872/0,
//     usWin 2588/1504.
//   Selawik-variable.ttf (same suite, OFL) [1024]: bit 7 clear; sTypo
//     808/-216/200, hhea 1012/-216/0, usWin 988/309; axes wght 300..400..700,
//     opsz 0..0..100 (flags 0); instances Light 300, Semilight 350, Regular
//     400, Semibold 600, Bold 700, all at opsz 0; no 'Ж' (U+0416).
//   NotoSans-Regular.ttf [1000]: bit 7 set; sTypo 1069/-293/0 = hhea.
//   NotoColorEmoji-subset.ttf (CBDT) [2048]: bit 7 clear; hhea 1900/-500/0;
//     CBLC strike 0 (109 ppem): hori.ascender=101, hori.descender=-27 (height 128).
//   NonSfnt.bdf (BDF, 8 ppem): FONT_ASCENT 6, FONT_DESCENT 2 (height 8).
//   MetricsZeroHhea.ttf, MetricsZeroTypo.ttf, MetricsMVAR.ttf [1000]: crafted
//     by tests/fonts/build_metrics_fonts.py (values in its header).
// At size_px == units per em, px equal font units.

import "core:math"
import "core:mem"
import "core:strings"
import "core:testing"
import core ".."
import ffi "../ffi"

LANA_FONT_PATH :: #directory + "/fonts/TestShapeLana.ttf"
SELAWIK_FONT_PATH :: #directory + "/fonts/Selawik-variable.ttf"
ZERO_HHEA_FONT_PATH :: #directory + "/fonts/MetricsZeroHhea.ttf"
ZERO_TYPO_FONT_PATH :: #directory + "/fonts/MetricsZeroTypo.ttf"
MVAR_FONT_PATH :: #directory + "/fonts/MetricsMVAR.ttf"
NON_SFNT_FONT_PATH :: #directory + "/fonts/NonSfnt.bdf"
NOTO_FONT_PATH :: #directory + "/fonts/NotoSans-Regular.ttf"
EMOJI_FONT_PATH :: #directory + "/fonts/NotoColorEmoji-subset.ttf"

WGHT :: core.Tag{'w', 'g', 'h', 't'}
OPSZ :: core.Tag{'o', 'p', 's', 'z'}

@(private = "file")
_load :: proc(t: ^testing.T, lib: ^core.Library, path: string) -> core.Face {
	face, err := core.face_load(lib, path)
	testing.expectf(t, err == .None, "face_load %s: %v", path, err)
	return face
}

@(private = "file")
_near :: proc(a, b: f32) -> bool {
	return math.abs(a - b) < 0.01
}

@(private = "file")
_expect_set :: proc(t: ^testing.T, what: string, got: core.Line_Metrics, asc, desc, gap: f32, loc := #caller_location) {
	testing.expectf(t, _near(got.ascent, asc) && _near(got.descent, desc) && _near(got.line_gap, gap),
		"%s: got %v/%v/%v, want %v/%v/%v", what, got.ascent, got.descent, got.line_gap, asc, desc, gap, loc = loc)
}

@(private = "file")
_ink :: proc(bmp: core.Bitmap) -> int {
	sum := 0
	for p in bmp.pixels do sum += int(p)
	return sum
}

@(test)
test_metrics_source_per_font :: proc(t: ^testing.T) {
	lib: core.Library
	testing.expect_value(t, core.library_init(&lib), core.Error.None)
	defer core.library_destroy(&lib)

	Case :: struct {
		path:              string,
		upem:              f32,
		source:            core.Metric_Source,
		has_os2:           bool,
		typo, hhea, win:   [3]f32,
		asc, desc, height: f32,
	}
	cases := [?]Case{
		// Bit 7 set: sTypo*, though hhea differs.
		{LANA_FONT_PATH, 2048, .Typo, true, {1556, -1600, 410}, {2439, -1872, 0}, {2588, -1504, 0}, 1556, -1600, 3566},
		// Bit 7 clear: hhea, though sTypo* differs.
		{SELAWIK_FONT_PATH, 1024, .Hhea, true, {808, -216, 200}, {1012, -216, 0}, {988, -309, 0}, 1012, -216, 1228},
		// Bit 7 set, sTypo* equal to hhea.
		{NOTO_FONT_PATH, 1000, .Typo, true, {1069, -293, 0}, {1069, -293, 0}, {1124, -395, 0}, 1069, -293, 1362},
		// Bitmap-only (CBDT): picks CBLC strike SbitLineMetrics (109 ppem: 101/-27, height 128),
		// while still exposing the SFNT OS/2 & hhea table sets scaled to size_px.
		{
			EMOJI_FONT_PATH, 109, .Strike, true,
			{1900 * 109.0 / 2048.0, -500 * 109.0 / 2048.0, 0},
			{1900 * 109.0 / 2048.0, -500 * 109.0 / 2048.0, 0},
			{1900 * 109.0 / 2048.0, -500 * 109.0 / 2048.0, 0},
			101, -27, 128,
		},
		// hhea zero, sTypo* non-zero: freetype sfobjs.c:1376 "use the OS/2
		// table's sTypo* metrics if they are non-zero".
		{ZERO_HHEA_FONT_PATH, 1000, .Typo, true, {800, -200, 100}, {0, 0, 0}, {900, -300, 0}, 800, -200, 1100},
		// hhea and sTypo* zero: sfobjs.c:1377 "Otherwise, use the OS/2 table's
		// usWin* metrics", height = ascender - descender (sfobjs.c:1407-1409).
		{ZERO_TYPO_FONT_PATH, 1000, .Win, true, {0, 0, 0}, {0, 0, 0}, {900, -300, 0}, 900, -300, 1200},
	}
	glyphs: [16]core.Glyph
	carets: [16]f32
	for c in cases {
		face := _load(t, &lib, c.path)
		if face == 0 do continue
		style := core.Style{face = face, size_px = c.upem}
		fm, err := core.face_metrics(&lib, style)
		testing.expectf(t, err == .None, "%s: face_metrics %v", c.path, err)
		testing.expectf(t, fm.source == c.source, "%s: source %v, want %v", c.path, fm.source, c.source)
		testing.expect_value(t, fm.has_os2, c.has_os2)
		testing.expect_value(t, fm.has_hhea, true)
		_expect_set(t, strings.concatenate({c.path, " typo"}, context.temp_allocator), fm.typo, c.typo[0], c.typo[1], c.typo[2])
		_expect_set(t, strings.concatenate({c.path, " hhea"}, context.temp_allocator), fm.hhea, c.hhea[0], c.hhea[1], c.hhea[2])
		_expect_set(t, strings.concatenate({c.path, " win"}, context.temp_allocator), fm.win, c.win[0], c.win[1], c.win[2])
		testing.expectf(t, _near(fm.ascent, c.asc) && _near(fm.descent, c.desc) && _near(fm.line_height, c.height),
			"%s: picked %v/%v/%v, want %v/%v/%v", c.path, fm.ascent, fm.descent, fm.line_height, c.asc, c.desc, c.height)

		// Line reports the same pick, with and without text.
		for text in ([?]string{"", " "}) {
			line, line_err := core.shape_line(&lib, text, style, glyphs[:], carets[:])
			testing.expectf(t, line_err == .None, "%s: shape_line %q: %v", c.path, text, line_err)
			testing.expectf(t, line.metrics_source == c.source, "%s: Line.metrics_source %v, want %v", c.path, line.metrics_source, c.source)
			testing.expectf(t, _near(line.ascent, c.asc) && _near(line.descent, c.desc) && _near(line.line_height, c.height),
				"%s %q: Line %v/%v/%v, want %v/%v/%v", c.path, text, line.ascent, line.descent, line.line_height, c.asc, c.desc, c.height)
		}

		// Metrics scale with size_px.
		half, half_err := core.face_metrics(&lib, core.Style{face = face, size_px = c.upem / 2})
		testing.expect_value(t, half_err, core.Error.None)
		testing.expectf(t, _near(half.ascent, c.asc / 2) && _near(half.line_height, c.height / 2),
			"%s: half size %v/%v", c.path, half.ascent, half.line_height)
	}
}

@(test)
test_face_metrics_errors_and_non_sfnt :: proc(t: ^testing.T) {
	lib: core.Library
	testing.expect_value(t, core.library_init(&lib), core.Error.None)
	defer core.library_destroy(&lib)
	face := _load(t, &lib, NOTO_FONT_PATH)

	_, err := core.face_metrics(nil, core.Style{face = face, size_px = 16})
	testing.expect_value(t, err, core.Error.Invalid_Argument)
	_, err = core.face_metrics(&lib, core.Style{face = 0, size_px = 16})
	testing.expect_value(t, err, core.Error.Invalid_Argument)
	_, err = core.face_metrics(&lib, core.Style{face = 9, size_px = 16})
	testing.expect_value(t, err, core.Error.Invalid_Argument)
	_, err = core.face_metrics(&lib, core.Style{face = face, size_px = 0})
	testing.expect_value(t, err, core.Error.Invalid_Argument)
	_, err = core.face_metrics(&lib, core.Style{face = face, size_px = math.inf_f32(1)})
	testing.expect_value(t, err, core.Error.Invalid_Argument)

	// Non-SFNT (BDF): accepted, no OS/2 or hhea tables, native format metrics.
	// NonSfnt.bdf has `SIZE 8 75 75`, `FONT_ASCENT 6`, `FONT_DESCENT 2`: at 75 dpi
	// FreeType sets y_ppem = (8 * 75 * 64 + 36) / 72 = 533 (8.328125 px), so at
	// that strike size strike_scale == 1 and metrics equal 6 / -2 / 8.
	ft_lib: ffi.FT_Library
	testing.expect_value(t, ffi.FT_Init_FreeType(&ft_lib), ffi.FT_Error(0))
	defer ffi.FT_Done_FreeType(ft_lib)
	ft_face: ffi.FT_Face
	testing.expect_value(t, ffi.FT_New_Face(ft_lib, NON_SFNT_FONT_PATH, 0, &ft_face), ffi.FT_Error(0))
	bdf_strike_px: f32 = 8
	if ft_face != nil {
		testing.expect(t, ft_face.face_flags & ffi.FT_FACE_FLAG_SFNT == 0, "the BDF face must not be SFNT")
		if ft_face.num_fixed_sizes > 0 && ft_face.available_sizes != nil && ft_face.available_sizes[0].y_ppem > 0 {
			bdf_strike_px = f32(ft_face.available_sizes[0].y_ppem) / 64.0
		}
		ffi.FT_Done_Face(ft_face)
	}
	bdf_face, bdf_err := core.face_load(&lib, NON_SFNT_FONT_PATH)
	testing.expect_value(t, bdf_err, core.Error.None)
	if bdf_err == .None {
		fm, fm_err := core.face_metrics(&lib, core.Style{face = bdf_face, size_px = bdf_strike_px})
		testing.expect_value(t, fm_err, core.Error.None)
		testing.expect_value(t, fm.source, core.Metric_Source.Native)
		testing.expect_value(t, fm.has_os2, false)
		testing.expect_value(t, fm.has_hhea, false)
		_expect_set(t, "bdf typo", fm.typo, 0, 0, 0)
		_expect_set(t, "bdf hhea", fm.hhea, 0, 0, 0)
		_expect_set(t, "bdf win", fm.win, 0, 0, 0)
		testing.expectf(t, _near(fm.ascent, 6) && _near(fm.descent, -2) && _near(fm.line_height, 8),
			"bdf strike_px: got %v/%v/%v, want 6/-2/8", fm.ascent, fm.descent, fm.line_height)

		// Scales proportionally with size_px.
		fm2x, fm2x_err := core.face_metrics(&lib, core.Style{face = bdf_face, size_px = bdf_strike_px * 2})
		testing.expect_value(t, fm2x_err, core.Error.None)
		testing.expectf(t, _near(fm2x.ascent, 12) && _near(fm2x.descent, -4) && _near(fm2x.line_height, 16),
			"bdf 2x: got %v/%v/%v, want 12/-4/16", fm2x.ascent, fm2x.descent, fm2x.line_height)

		// Shapes and reports Metric_Source.Native on Line.
		glyphs: [8]core.Glyph
		carets: [8]f32
		line, line_err := core.shape_line(&lib, "A", core.Style{face = bdf_face, size_px = bdf_strike_px}, glyphs[:], carets[:])
		testing.expect_value(t, line_err, core.Error.None)
		testing.expect_value(t, line.metrics_source, core.Metric_Source.Native)
		testing.expect_value(t, len(line.glyphs), 1)
		testing.expectf(t, _near(line.ascent, 6) && _near(line.descent, -2) && _near(line.line_height, 8),
			"bdf line: got %v/%v/%v, want 6/-2/8", line.ascent, line.descent, line.line_height)
	}
}

@(test)
test_face_axes_and_instances :: proc(t: ^testing.T) {
	lib: core.Library
	testing.expect_value(t, core.library_init(&lib), core.Error.None)
	defer core.library_destroy(&lib)
	selawik := _load(t, &lib, SELAWIK_FONT_PATH)
	noto := _load(t, &lib, NOTO_FONT_PATH)

	axes: [4]core.Axis
	n, err := core.face_axes(&lib, selawik, axes[:])
	testing.expect_value(t, err, core.Error.None)
	testing.expect_value(t, n, 2)
	testing.expect_value(t, axes[0], core.Axis{tag = WGHT, min = 300, default = 400, max = 700, hidden = false})
	testing.expect_value(t, axes[1], core.Axis{tag = OPSZ, min = 0, default = 0, max = 100, hidden = false})

	// Too small: the count and Capacity, nothing written.
	small: [1]core.Axis
	n, err = core.face_axes(&lib, selawik, small[:])
	testing.expect_value(t, err, core.Error.Capacity)
	testing.expect_value(t, n, 2)
	testing.expect_value(t, small[0], core.Axis{})

	instances: [8]core.Instance
	coords: [16]f32
	n, err = core.face_instances(&lib, selawik, instances[:], coords[:])
	testing.expect_value(t, err, core.Error.None)
	testing.expect_value(t, n, 5)
	want_names := [5]string{"Light", "Semilight", "Regular", "Semibold", "Bold"}
	want_wght := [5]f32{300, 350, 400, 600, 700}
	for i in 0 ..< min(n, 5) {
		testing.expect_value(t, instances[i].name, want_names[i])
		testing.expect_value(t, len(instances[i].coords), 2)
		if len(instances[i].coords) == 2 {
			testing.expect_value(t, instances[i].coords[0], want_wght[i])
			testing.expect_value(t, instances[i].coords[1], f32(0))
		}
	}
	_, err = core.face_instances(&lib, selawik, instances[:4], coords[:])
	testing.expect_value(t, err, core.Error.Capacity)
	_, err = core.face_instances(&lib, selawik, instances[:], coords[:9])
	testing.expect_value(t, err, core.Error.Capacity)

	// A face that is not variable has no axes and no instances.
	n, err = core.face_axes(&lib, noto, axes[:])
	testing.expect(t, n == 0 && err == .None, "Noto Sans has no axes")
	n, err = core.face_instances(&lib, noto, instances[:], coords[:])
	testing.expect(t, n == 0 && err == .None, "Noto Sans has no instances")

	_, err = core.face_axes(&lib, 0, axes[:])
	testing.expect_value(t, err, core.Error.Invalid_Argument)
	_, err = core.face_instances(nil, selawik, instances[:], coords[:])
	testing.expect_value(t, err, core.Error.Invalid_Argument)
}

@(test)
test_variation_changes_advances_and_raster :: proc(t: ^testing.T) {
	lib: core.Library
	testing.expect_value(t, core.library_init(&lib), core.Error.None)
	defer core.library_destroy(&lib)
	face := _load(t, &lib, SELAWIK_FONT_PATH)

	glyphs: [64]core.Glyph
	carets: [64]f32
	text :: "Hamburgefonstiv"
	width :: proc(t: ^testing.T, lib: ^core.Library, style: core.Style, glyphs: []core.Glyph, carets: []f32) -> f32 {
		line, err := core.shape_line(lib, text, style, glyphs, carets)
		testing.expect_value(t, err, core.Error.None)
		return line.width
	}
	light := core.Style{face = face, size_px = 32, variations = {{WGHT, 300}}}
	bold := core.Style{face = face, size_px = 32, variations = {{WGHT, 700}}}
	regular := core.Style{face = face, size_px = 32, variations = {{WGHT, 400}}}
	plain := core.Style{face = face, size_px = 32}

	w_light := width(t, &lib, light, glyphs[:], carets[:])
	w_bold := width(t, &lib, bold, glyphs[:], carets[:])
	w_regular := width(t, &lib, regular, glyphs[:], carets[:])
	w_plain := width(t, &lib, plain, glyphs[:], carets[:])
	testing.expectf(t, w_light < w_plain && w_plain < w_bold, "widths light %v, default %v, bold %v", w_light, w_plain, w_bold)
	testing.expect_value(t, w_regular, w_plain) // wght 400 is the default
	// Back to light after bold: the coordinates are set again, not left over.
	testing.expect_value(t, width(t, &lib, light, glyphs[:], carets[:]), w_light)

	// Raster: the bold H has more ink than the light H.
	line, err := core.shape_line(&lib, "H", plain, glyphs[:], carets[:])
	testing.expect_value(t, err, core.Error.None)
	h := line.glyphs[0]
	b_light, e1 := core.glyph_raster(&lib, h, light)
	testing.expect_value(t, e1, core.Error.None)
	ink_light := _ink(b_light)
	b_bold, e2 := core.glyph_raster(&lib, h, bold)
	testing.expect_value(t, e2, core.Error.None)
	ink_bold := _ink(b_bold)
	testing.expectf(t, ink_bold > ink_light * 5 / 4, "bold H ink %d, light H ink %d", ink_bold, ink_light)
}

@(test)
test_variation_cache_keeps_instances_apart :: proc(t: ^testing.T) {
	lib: core.Library
	testing.expect_value(t, core.library_init(&lib), core.Error.None)
	defer core.library_destroy(&lib)
	face := _load(t, &lib, SELAWIK_FONT_PATH)
	glyphs: [8]core.Glyph
	carets: [8]f32
	line, err := core.shape_line(&lib, "H", core.Style{face = face, size_px = 24}, glyphs[:], carets[:])
	testing.expect_value(t, err, core.Error.None)
	h := line.glyphs[0]

	light := core.Style{face = face, size_px = 24, variations = {{WGHT, 300}}}
	bold := core.Style{face = face, size_px = 24, variations = {{WGHT, 700}}}
	b1, _ := core.glyph_raster(&lib, h, light)
	light_px := make([]u8, len(b1.pixels))
	defer delete(light_px)
	copy(light_px, b1.pixels)
	light_w := b1.width
	b2, _ := core.glyph_raster(&lib, h, bold)
	st := core.library_glyph_cache_stats(&lib)
	testing.expect_value(t, st.misses, u64(2))
	testing.expect_value(t, st.hits, u64(0))
	testing.expect(t, b2.width != light_w || _ink(b2) != _ink(core.Bitmap{pixels = light_px}), "bold and light H must differ")

	b3, _ := core.glyph_raster(&lib, h, light)
	st = core.library_glyph_cache_stats(&lib)
	testing.expect_value(t, st.hits, u64(1))
	testing.expect_value(t, st.misses, u64(2))
	testing.expect(t, mem.compare(b3.pixels, light_px) == 0, "light H from the cache must be the light bitmap")

	// Order of variations does not make a new instance; neither does a value
	// at the axis default (opsz 0).
	reordered := core.Style{face = face, size_px = 24, variations = {{OPSZ, 0}, {WGHT, 700}}}
	_, _ = core.glyph_raster(&lib, h, reordered)
	testing.expect_value(t, core.library_glyph_cache_stats(&lib).hits, u64(2))
}

@(test)
test_variation_errors :: proc(t: ^testing.T) {
	lib: core.Library
	testing.expect_value(t, core.library_init(&lib, core.Config{max_variations = 2}), core.Error.None)
	defer core.library_destroy(&lib)
	selawik := _load(t, &lib, SELAWIK_FONT_PATH)
	noto := _load(t, &lib, NOTO_FONT_PATH)
	glyphs: [8]core.Glyph
	carets: [8]f32
	line, _ := core.shape_line(&lib, "H", core.Style{face = selawik, size_px = 16}, glyphs[:], carets[:])
	h := line.glyphs[0]

	Bad :: struct {
		why:  string,
		face: core.Face,
		vars: []core.Variation,
		want: core.Error,
	}
	bad := [?]Bad{
		{"unknown tag", selawik, {{core.Tag{'x', 'x', 'x', 'x'}, 1}}, .Invalid_Argument},
		{"tag of no axis on a face that is not variable", noto, {{WGHT, 700}}, .Invalid_Argument},
		{"duplicate tag", selawik, {{WGHT, 500}, {WGHT, 600}}, .Invalid_Argument},
		{"NaN value", selawik, {{WGHT, math.nan_f32()}}, .Invalid_Argument},
		{"infinite value", selawik, {{WGHT, math.inf_f32(-1)}}, .Invalid_Argument},
		{"more than Config.max_variations", selawik, {{WGHT, 500}, {OPSZ, 10}, {core.Tag{'x', 'x', 'x', 'x'}, 1}}, .Capacity},
	}
	for b in bad {
		style := core.Style{face = b.face, size_px = 16, variations = b.vars}
		_, e1 := core.shape_line(&lib, "H", style, glyphs[:], carets[:])
		testing.expectf(t, e1 == b.want, "%s: shape_line %v, want %v", b.why, e1, b.want)
		_, e2 := core.glyph_raster(&lib, h, style)
		testing.expectf(t, e2 == b.want, "%s: glyph_raster %v, want %v", b.why, e2, b.want)
		_, e3 := core.face_metrics(&lib, style)
		testing.expectf(t, e3 == b.want, "%s: face_metrics %v, want %v", b.why, e3, b.want)
	}
	testing.expect_value(t, core.library_init(&lib, core.Config{max_variations = -1}), core.Error.Invalid_Argument)
}

// Out of range values are clamped to the axis (otvaroverview: "Force the
// user-scale coordinate value to be in range by clamping to the minimum and
// maximum values"): wght 2000 is wght 700, wght -5 is wght 300, the same
// instance, so the glyph cache hits.
@(test)
test_variation_out_of_range_clamps :: proc(t: ^testing.T) {
	lib: core.Library
	testing.expect_value(t, core.library_init(&lib), core.Error.None)
	defer core.library_destroy(&lib)
	face := _load(t, &lib, SELAWIK_FONT_PATH)
	glyphs: [64]core.Glyph
	carets: [64]f32

	Pair :: struct {
		inside, outside: f32,
	}
	for p in ([?]Pair{{700, 2000}, {300, -5}}) {
		inside := core.Style{face = face, size_px = 20, variations = {{WGHT, p.inside}}}
		outside := core.Style{face = face, size_px = 20, variations = {{WGHT, p.outside}}}
		a, e1 := core.shape_line(&lib, "Hamburgefonstiv", inside, glyphs[:], carets[:])
		testing.expect_value(t, e1, core.Error.None)
		w := a.width
		h := a.glyphs[0]
		b, e2 := core.shape_line(&lib, "Hamburgefonstiv", outside, glyphs[:], carets[:])
		testing.expect_value(t, e2, core.Error.None)
		testing.expectf(t, b.width == w, "wght %v width %v, wght %v width %v", p.outside, b.width, p.inside, w)

		_, _ = core.glyph_raster(&lib, h, inside)
		hits := core.library_glyph_cache_stats(&lib).hits
		_, _ = core.glyph_raster(&lib, h, outside)
		testing.expect_value(t, core.library_glyph_cache_stats(&lib).hits, hits + 1)
	}
}

// MVAR deltas (MetricsMVAR.ttf, masters at wght 100/400/900, no avar): at a
// master the delta is the master's difference; at wght 650 half of the 900
// one, at wght 250 half of the 100 one. 'hasc'/'hdsc'/'hlgp' move both the
// sTypo* and the hhea set, 'hcla'/'hcld' the usWin* set (harfbuzz 14.5.1
// src/hb-ot-metrics.cc:81-89,161-162).
@(test)
test_mvar_deltas :: proc(t: ^testing.T) {
	lib: core.Library
	testing.expect_value(t, core.library_init(&lib), core.Error.None)
	defer core.library_destroy(&lib)
	face := _load(t, &lib, MVAR_FONT_PATH)

	Case :: struct {
		wght:            f32,
		typo, hhea, win: [3]f32,
	}
	cases := [?]Case{
		{400, {800, -200, 100}, {950, -250, 0}, {1000, -300, 0}},
		{900, {900, -260, 140}, {1050, -310, 40}, {1100, -350, 0}},
		{650, {850, -230, 120}, {1000, -280, 20}, {1050, -325, 0}},
		{100, {760, -180, 80}, {910, -230, -20}, {960, -280, 0}},
		{250, {780, -190, 90}, {930, -240, -10}, {980, -290, 0}},
	}
	glyphs: [8]core.Glyph
	carets: [8]f32
	for c in cases {
		style := core.Style{face = face, size_px = 1000, variations = {{WGHT, c.wght}}}
		fm, err := core.face_metrics(&lib, style)
		testing.expect_value(t, err, core.Error.None)
		testing.expect_value(t, fm.source, core.Metric_Source.Hhea)
		_expect_set(t, "typo", fm.typo, c.typo[0], c.typo[1], c.typo[2])
		_expect_set(t, "hhea", fm.hhea, c.hhea[0], c.hhea[1], c.hhea[2])
		_expect_set(t, "win", fm.win, c.win[0], c.win[1], c.win[2])
		line, line_err := core.shape_line(&lib, "A", style, glyphs[:], carets[:])
		testing.expect_value(t, line_err, core.Error.None)
		testing.expectf(t, _near(line.ascent, c.hhea[0]) && _near(line.descent, c.hhea[1]) &&
			_near(line.line_height, c.hhea[0] - c.hhea[1] + c.hhea[2]),
			"wght %v: Line %v/%v/%v", c.wght, line.ascent, line.descent, line.line_height)
	}
}

// A fallback face takes only the variations of axes it has: Noto Sans (no
// axes) draws 'Ж' for Selawik (no 'Ж') at its default, from the same cache
// entry as without variations.
@(test)
test_variations_on_fallback_faces :: proc(t: ^testing.T) {
	lib: core.Library
	testing.expect_value(t, core.library_init(&lib), core.Error.None)
	defer core.library_destroy(&lib)
	selawik := _load(t, &lib, SELAWIK_FONT_PATH)
	noto := _load(t, &lib, NOTO_FONT_PATH)
	testing.expect_value(t, core.fallback_append(&lib, selawik, noto), core.Error.None)

	glyphs: [8]core.Glyph
	carets: [8]f32
	plain := core.Style{face = selawik, size_px = 24}
	bold := core.Style{face = selawik, size_px = 24, variations = {{WGHT, 700}}}
	a, e1 := core.shape_line(&lib, "HЖ", plain, glyphs[:], carets[:])
	testing.expect_value(t, e1, core.Error.None)
	plain_zhe := a.glyphs[1]
	bold_glyphs: [8]core.Glyph
	b, e2 := core.shape_line(&lib, "HЖ", bold, bold_glyphs[:], carets[:])
	testing.expect_value(t, e2, core.Error.None)
	testing.expect_value(t, b.missing_graphemes, 0)
	testing.expect_value(t, b.glyphs[1].face, noto)
	testing.expect_value(t, b.glyphs[1].x_advance, plain_zhe.x_advance)
	testing.expect(t, b.glyphs[0].x_advance > a.glyphs[0].x_advance, "Selawik H is wider at wght 700")

	_, r1 := core.glyph_raster(&lib, plain_zhe, plain)
	testing.expect_value(t, r1, core.Error.None)
	hits := core.library_glyph_cache_stats(&lib).hits
	_, r2 := core.glyph_raster(&lib, b.glyphs[1], bold)
	testing.expect_value(t, r2, core.Error.None)
	testing.expect_value(t, core.library_glyph_cache_stats(&lib).hits, hits + 1)
}

// With more distinct instances than Config.max_var_instances, the least
// recently used id is recycled and its glyphs leave the cache: a later call
// for it misses and draws the right bitmap, never another instance's.
@(test)
test_variation_instance_recycling :: proc(t: ^testing.T) {
	ref: core.Library
	testing.expect_value(t, core.library_init(&ref), core.Error.None)
	defer core.library_destroy(&ref)
	ref_face := _load(t, &ref, SELAWIK_FONT_PATH)

	lib: core.Library
	testing.expect_value(t, core.library_init(&lib, core.Config{max_var_instances = 2}), core.Error.None)
	defer core.library_destroy(&lib)
	face := _load(t, &lib, SELAWIK_FONT_PATH)

	glyphs: [8]core.Glyph
	carets: [8]f32
	line, _ := core.shape_line(&lib, "H", core.Style{face = face, size_px = 24}, glyphs[:], carets[:])
	h := line.glyphs[0]

	weights := [?]f32{300, 500, 700, 300, 500}
	for w, i in weights {
		style := core.Style{face = face, size_px = 24, variations = {{WGHT, w}}}
		before := core.library_glyph_cache_stats(&lib)
		bmp, err := core.glyph_raster(&lib, h, style)
		testing.expect_value(t, err, core.Error.None)
		after := core.library_glyph_cache_stats(&lib)
		// 300 and 500 were recycled by 700 and 300 again: every call misses.
		testing.expectf(t, after.misses == before.misses + 1, "call %d (wght %v) should miss", i, w)
		ref_bmp, ref_err := core.glyph_raster(&ref, core.Glyph{face = ref_face, glyph_id = h.glyph_id}, core.Style{face = ref_face, size_px = 24, variations = {{WGHT, w}}})
		testing.expect_value(t, ref_err, core.Error.None)
		testing.expectf(t, bmp.width == ref_bmp.width && mem.compare(bmp.pixels, ref_bmp.pixels) == 0, "call %d (wght %v): bitmap differs from a fresh library", i, w)
	}
	testing.expect(t, core.library_glyph_cache_stats(&lib).evictions >= 3, "recycled instances drop their glyphs")
}

@(test)
test_variation_zero_allocations_after_warmup :: proc(t: ^testing.T) {
	lib: core.Library
	testing.expect_value(t, core.library_init(&lib), core.Error.None)
	defer core.library_destroy(&lib)
	selawik := _load(t, &lib, SELAWIK_FONT_PATH)
	noto := _load(t, &lib, NOTO_FONT_PATH)
	testing.expect_value(t, core.fallback_append(&lib, selawik, noto), core.Error.None)

	styles := [?]core.Style{
		{face = selawik, size_px = 16, variations = {{WGHT, 650}}},
		{face = selawik, size_px = 16, variations = {{WGHT, 320}, {OPSZ, 40}}},
		{face = selawik, size_px = 16},
	}
	glyphs: [64]core.Glyph
	carets: [64]f32
	run :: proc(t: ^testing.T, lib: ^core.Library, styles: []core.Style, glyphs: []core.Glyph, carets: []f32) {
		for style in styles {
			line, err := core.shape_line(lib, "Variable Жж fonts", style, glyphs, carets)
			testing.expect_value(t, err, core.Error.None)
			for g in line.glyphs {
				_, r_err := core.glyph_raster(lib, g, style)
				testing.expect_value(t, r_err, core.Error.None)
			}
			_, m_err := core.face_metrics(lib, style)
			testing.expect_value(t, m_err, core.Error.None)
		}
	}
	run(t, &lib, styles[:], glyphs[:], carets[:])

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	context.temp_allocator = mem.tracking_allocator(&track)
	for _ in 0 ..< 10 do run(t, &lib, styles[:], glyphs[:], carets[:])
	testing.expect_value(t, track.total_allocation_count, 0)
}

// A face loaded as a named instance (face_index bits 16-30, freetype
// freetype.h:2643-2646) starts there: Selawik loaded as instance 5 (Bold, wght
// 700) shapes without variations as the plain face does at wght 700, and a
// variation moves it from there (wght 300 = Light).
@(test)
test_named_instance_face_is_its_base :: proc(t: ^testing.T) {
	lib: core.Library
	testing.expect_value(t, core.library_init(&lib), core.Error.None)
	defer core.library_destroy(&lib)
	plain := _load(t, &lib, SELAWIK_FONT_PATH)
	bold, err := core.face_load(&lib, SELAWIK_FONT_PATH, 5 << 16)
	testing.expect_value(t, err, core.Error.None)

	glyphs: [64]core.Glyph
	carets: [64]f32
	width :: proc(t: ^testing.T, lib: ^core.Library, style: core.Style, glyphs: []core.Glyph, carets: []f32) -> f32 {
		line, err := core.shape_line(lib, "Hamburgefonstiv", style, glyphs, carets)
		testing.expect_value(t, err, core.Error.None)
		return line.width
	}
	w_plain_700 := width(t, &lib, {face = plain, size_px = 20, variations = {{WGHT, 700}}}, glyphs[:], carets[:])
	w_plain_300 := width(t, &lib, {face = plain, size_px = 20, variations = {{WGHT, 300}}}, glyphs[:], carets[:])
	w_plain := width(t, &lib, {face = plain, size_px = 20}, glyphs[:], carets[:])
	w_bold := width(t, &lib, {face = bold, size_px = 20}, glyphs[:], carets[:])
	w_bold_300 := width(t, &lib, {face = bold, size_px = 20, variations = {{WGHT, 300}}}, glyphs[:], carets[:])
	testing.expectf(t, w_bold == w_plain_700 && w_bold != w_plain, "bold instance %v, plain at 700 %v, plain %v", w_bold, w_plain_700, w_plain)
	testing.expect_value(t, w_bold_300, w_plain_300)

	// Axis defaults stay the 'fvar' ones.
	axes: [2]core.Axis
	_, axes_err := core.face_axes(&lib, bold, axes[:])
	testing.expect_value(t, axes_err, core.Error.None)
	testing.expect_value(t, axes[0].default, f32(400))
}
