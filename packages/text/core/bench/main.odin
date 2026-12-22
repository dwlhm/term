package text_core_bench

// Micro-benchmarks for packages/text/core:
//   - shape_line, 80-char Latin line, Noto Sans (tests/fonts), warm
//   - shape_line, Latin + the 13 TC2 emoji samples, explicit chain
//     Noto Sans -> Noto Color Emoji subset (no OS), warm
//   - shape_line with fallback_system (CoreText on macOS, Fontconfig on
//     Linux) on the same mixed line: cold (the first call on a fresh Library,
//     which asks the OS and loads its faces) and warm
//   - glyph_raster cache hit and miss, Gray8 (Noto Sans) and BGRA (emoji)
//   - shape_line and glyph_raster hit/miss with a variation that is not the
//     default (Selawik-variable, wght 650; tests/fonts), warm
//
// Prints median/max nanoseconds per call and Odin heap allocations, counted on
// the context allocators and on the allocator each Library was created with.
// FreeType, HarfBuzz and CoreText/Fontconfig allocate with malloc, which these
// counts do not see. Zero Odin allocations on warm operations is a hard check,
// and each op's median must stay under its time target (below).
//
//	odin run packages/text/core/bench -o:speed

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import tc ".."

RUNS :: 25
SHAPE_BATCH :: 1_000
RASTER_BATCH :: 10_000
SIZE_PX :: 16.0
// The miss benches cycle through more distinct glyphs than the cache holds,
// so LRU evicts each glyph before it comes back: every call misses.
MISS_CACHE_ENTRIES :: 8
MISS_CACHE_BYTES :: 8 << 20

FONT_PATH :: #directory + "/../tests/fonts/NotoSans-Regular.ttf"
EMOJI_FONT_PATH :: #directory + "/../tests/fonts/NotoColorEmoji-subset.ttf"
VAR_FONT_PATH :: #directory + "/../tests/fonts/Selawik-variable.ttf"
VAR_WGHT :: 650 // Selawik wght 300..400..700: not the default, not a master

LATIN_80 :: "The quick brown fox jumps over the lazy dog; pack my box with five dozen jugs ok"
// The 13 TC2 emoji samples (tests/fallback_test.odin, emoji-test.txt 18.0).
EMOJI_13 :: "\U0001F600\U0001F680❤️☀️1️⃣#️⃣" +
	"\U0001F1EE\U0001F1E9\U0001F1EF\U0001F1F5\U0001F44D\U0001F3FD\U0001F44B\U0001F3FB" +
	"\U0001F468‍\U0001F469‍\U0001F467‍\U0001F466\U0001F469‍\U0001F4BB\U0001F468‍\U0001F680"
MIXED :: "Mixed line with emoji: " + EMOJI_13 + " end"

MAX_GLYPHS :: 256
MAX_CARETS :: 256

Result :: struct {
	median_ns: f64,
	max_ns:    f64,
	allocs:    i64,
}

// lib_track counts allocations made through any Library's own allocator.
lib_track: mem.Tracking_Allocator

Shape_Ctx :: struct {
	lib:    ^tc.Library,
	text:   string,
	style:  tc.Style,
	glyphs: [MAX_GLYPHS]tc.Glyph,
	carets: [MAX_CARETS]f32,
}

Raster_Ctx :: struct {
	lib:    ^tc.Library,
	glyphs: []tc.Glyph,
	style:  tc.Style,
	next:   int,
}

shape_op :: proc(user: rawptr) -> u64 {
	c := (^Shape_Ctx)(user)
	line, err := tc.shape_line(c.lib, c.text, c.style, c.glyphs[:], c.carets[:])
	if err != .None do fatal("shape_line: %v", err)
	return u64(len(line.glyphs)) + u64(line.width)
}

raster_op :: proc(user: rawptr) -> u64 {
	c := (^Raster_Ctx)(user)
	g := c.glyphs[c.next]
	c.next = (c.next + 1) % len(c.glyphs)
	bmp, err := tc.glyph_raster(c.lib, g, c.style)
	if err != .None do fatal("glyph_raster: %v", err)
	return u64(bmp.width) + u64(len(bmp.pixels))
}

fatal :: proc(format: string, args: ..any) -> ! {
	fmt.eprintfln(format, ..args)
	os.exit(1)
}

measure :: proc(batch: int, fn: proc(user: rawptr) -> u64, user: rawptr) -> (res: Result, sink: u64) {
	for _ in 0 ..< max(batch / 10, 1) {
		sink ~= fn(user)
	}
	samples: [RUNS]f64
	for run in 0 ..< RUNS {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		lib_before := lib_track.total_allocation_count
		{
			context.allocator = mem.tracking_allocator(&track)
			context.temp_allocator = mem.tracking_allocator(&track)
			start := time.tick_now()
			for _ in 0 ..< batch {
				sink ~= fn(user)
			}
			samples[run] = f64(time.duration_nanoseconds(time.tick_since(start))) / f64(batch)
		}
		res.allocs += track.total_allocation_count + (lib_track.total_allocation_count - lib_before)
		mem.tracking_allocator_destroy(&track)
	}
	slice.sort(samples[:])
	res.median_ns = samples[RUNS / 2]
	res.max_ns = samples[RUNS - 1]
	return
}

new_library :: proc(lib: ^tc.Library, cfg: tc.Config = {}) {
	if err := tc.library_init(lib, cfg, mem.tracking_allocator(&lib_track)); err != .None {
		fatal("library_init: %v", err)
	}
}

load :: proc(lib: ^tc.Library, path: string) -> tc.Face {
	face, err := tc.face_load(lib, path)
	if err != .None do fatal("face_load %s: %v", path, err)
	return face
}

// distinct_glyphs shapes text and returns its glyphs with distinct glyph ids
// from face that draw something (a space rasterizes to an empty bitmap),
// allocated with the default allocator, outside any measurement.
distinct_glyphs :: proc(lib: ^tc.Library, text: string, style: tc.Style, face: tc.Face) -> []tc.Glyph {
	glyphs: [MAX_GLYPHS]tc.Glyph
	carets: [MAX_CARETS]f32
	line, err := tc.shape_line(lib, text, style, glyphs[:], carets[:])
	if err != .None do fatal("shape_line: %v", err)
	out := make([dynamic]tc.Glyph)
	outer: for g in line.glyphs {
		if g.face != face || g.glyph_id == 0 do continue
		for o in out do if o.glyph_id == g.glyph_id do continue outer
		bmp, raster_err := tc.glyph_raster(lib, g, style)
		if raster_err != .None do fatal("glyph_raster: %v", raster_err)
		if bmp.width == 0 do continue
		append(&out, g)
	}
	return out[:]
}

// check_raster runs fn over every glyph of c once and checks the cache saw
// want_hits hits (0 or len(glyphs)) and that bitmaps have want format.
check_raster :: proc(name: string, c: ^Raster_Ctx, want_hit: bool, want: tc.Pixel_Format) {
	before := tc.library_glyph_cache_stats(c.lib)
	for _ in 0 ..< 2 * len(c.glyphs) {
		g := c.glyphs[c.next]
		c.next = (c.next + 1) % len(c.glyphs)
		bmp, err := tc.glyph_raster(c.lib, g, c.style)
		if err != .None do fatal("%s: glyph_raster: %v", name, err)
		if bmp.format != want || bmp.width == 0 do fatal("%s: bitmap %v %dx%d, want %v", name, bmp.format, bmp.width, bmp.height, want)
	}
	after := tc.library_glyph_cache_stats(c.lib)
	calls := u64(2 * len(c.glyphs))
	hits, misses := after.hits - before.hits, after.misses - before.misses
	if want_hit && (hits != calls || misses != 0) do fatal("%s: %d hits, %d misses over %d calls; want all hits", name, hits, misses, calls)
	if !want_hit && (misses != calls || hits != 0) do fatal("%s: %d hits, %d misses over %d calls; want all misses", name, hits, misses, calls)
}

Row :: struct {
	name:  string,
	res:   Result,
	check: bool, // warm: zero allocations required
	note:  string,
}

main :: proc() {
	allocs_only := false
	for arg in os.args[1:] {
		if arg == "--allocs-only" {
			allocs_only = true
		} else {
			fatal("unknown argument: %s (supported: --allocs-only)", arg)
		}
	}

	mem.tracking_allocator_init(&lib_track, context.allocator)
	if len(LATIN_80) != 80 do fatal("LATIN_80 is %d bytes, want 80", len(LATIN_80))

	rows := make([dynamic]Row)
	sink: u64

	// Explicit faces: Noto Sans with the emoji subset appended.
	lib: tc.Library
	new_library(&lib)
	defer tc.library_destroy(&lib)
	sans := load(&lib, FONT_PATH)
	emoji := load(&lib, EMOJI_FONT_PATH)
	if err := tc.fallback_append(&lib, sans, emoji); err != .None do fatal("fallback_append: %v", err)
	style := tc.Style{face = sans, size_px = SIZE_PX}

	latin := new(Shape_Ctx)
	latin^ = Shape_Ctx{lib = &lib, text = LATIN_80, style = style}
	mixed := new(Shape_Ctx)
	mixed^ = Shape_Ctx{lib = &lib, text = MIXED, style = style}
	{
		line, err := tc.shape_line(&lib, MIXED, style, mixed.glyphs[:], mixed.carets[:])
		if err != .None || line.missing_graphemes != 0 do fatal("mixed line: %v, %d missing", err, line.missing_graphemes)
		emoji_glyphs := 0
		for g in line.glyphs do if g.face == emoji do emoji_glyphs += 1
		if emoji_glyphs < 13 do fatal("mixed line: %d emoji glyphs, want at least 13", emoji_glyphs)
	}
	r, s := measure(SHAPE_BATCH, shape_op, latin)
	sink ~= s
	append(&rows, Row{"shape_line latin 80, warm", r, true, ""})
	r, s = measure(SHAPE_BATCH, shape_op, mixed)
	sink ~= s
	append(&rows, Row{"shape_line latin+13 emoji, chain, warm", r, true, ""})

	// A variable face at a coordinate that is not its default.
	var_face := load(&lib, VAR_FONT_PATH)
	var_vars := []tc.Variation{{tc.Tag{'w', 'g', 'h', 't'}, VAR_WGHT}}
	var_style := tc.Style{face = var_face, size_px = SIZE_PX, variations = var_vars}
	{
		plain_line, plain_err := tc.shape_line(&lib, LATIN_80, {face = var_face, size_px = SIZE_PX}, latin.glyphs[:], latin.carets[:])
		plain_width := plain_line.width
		var_line, var_err := tc.shape_line(&lib, LATIN_80, var_style, latin.glyphs[:], latin.carets[:])
		if plain_err != .None || var_err != .None || !(var_line.width > plain_width) {
			fatal("variation line: %v %v, width %v at wght %v, %v at the default", plain_err, var_err, var_line.width, VAR_WGHT, plain_width)
		}
	}
	var_shape := new(Shape_Ctx)
	var_shape^ = Shape_Ctx{lib = &lib, text = LATIN_80, style = var_style}
	r, s = measure(SHAPE_BATCH, shape_op, var_shape)
	sink ~= s
	append(&rows, Row{"shape_line latin 80, wght 650, warm", r, true, ""})

	// fallback_system: cold = the first shape_line on a fresh Library.
	{
		cold: [RUNS]f64
		cold_allocs: i64
		supported := true
		first_ns: f64
		for run in 0 ..< RUNS {
			sys_lib: tc.Library
			new_library(&sys_lib)
			base := load(&sys_lib, FONT_PATH)
			if err := tc.fallback_system(&sys_lib, base); err != .None {
				if err == .Unsupported {
					supported = false
					tc.library_destroy(&sys_lib)
					break
				}
				fatal("fallback_system: %v", err)
			}
			ctx := new(Shape_Ctx)
			ctx^ = Shape_Ctx{lib = &sys_lib, text = MIXED, style = {face = base, size_px = SIZE_PX}}
			track: mem.Tracking_Allocator
			mem.tracking_allocator_init(&track, context.allocator)
			lib_before := lib_track.total_allocation_count
			{
				context.allocator = mem.tracking_allocator(&track)
				context.temp_allocator = mem.tracking_allocator(&track)
				start := time.tick_now()
				sink ~= shape_op(ctx)
				cold[run] = f64(time.duration_nanoseconds(time.tick_since(start)))
			}
			cold_allocs += track.total_allocation_count + (lib_track.total_allocation_count - lib_before)
			mem.tracking_allocator_destroy(&track)
			if run == 0 do first_ns = cold[0]

			line, err := tc.shape_line(&sys_lib, MIXED, ctx.style, ctx.glyphs[:], ctx.carets[:])
			if err != .None || line.missing_graphemes != 0 do fatal("system fallback: %v, %d missing", err, line.missing_graphemes)
			if run == RUNS - 1 {
				r, s = measure(SHAPE_BATCH, shape_op, ctx)
				sink ~= s
				append(&rows, Row{"shape_line latin+13 emoji, system, warm", r, true, ""})
			}
			free(ctx)
			tc.library_destroy(&sys_lib)
		}
		if supported {
			slice.sort(cold[:])
			note := fmt.aprintf("first call in this process: %.0f ns", first_ns)
			inject_at(&rows, len(rows) - 1, Row{"shape_line latin+13 emoji, system, cold", {cold[RUNS / 2], cold[RUNS - 1], cold_allocs}, false, note})
		} else {
			append(&rows, Row{"shape_line system fallback", {}, false, "skipped: fallback_system is Unsupported on this OS"})
		}
	}

	// glyph_raster.
	gray := distinct_glyphs(&lib, LATIN_80, style, sans)
	color := distinct_glyphs(&lib, EMOJI_13, style, emoji)
	var_gray := distinct_glyphs(&lib, LATIN_80, var_style, var_face)
	if len(gray) <= MISS_CACHE_ENTRIES || len(color) <= MISS_CACHE_ENTRIES || len(var_gray) <= MISS_CACHE_ENTRIES {
		fatal("miss benches need more than %d distinct glyphs: gray %d, color %d, variable %d", MISS_CACHE_ENTRIES, len(gray), len(color), len(var_gray))
	}
	raster_hits: {
		hit_gray := Raster_Ctx{lib = &lib, glyphs = gray[:1], style = style}
		// The first call fills the cache; every later call hits.
		_ = raster_op(&hit_gray)
		check_raster("hit gray", &hit_gray, true, .Gray8)
		r, s = measure(RASTER_BATCH, raster_op, &hit_gray)
		sink ~= s
		append(&rows, Row{"glyph_raster hit, gray", r, true, ""})

		hit_color := Raster_Ctx{lib = &lib, glyphs = color[:1], style = style}
		_ = raster_op(&hit_color)
		check_raster("hit bgra", &hit_color, true, .BGRA8_Premultiplied)
		r, s = measure(RASTER_BATCH, raster_op, &hit_color)
		sink ~= s
		append(&rows, Row{"glyph_raster hit, bgra", r, true, ""})

		hit_var := Raster_Ctx{lib = &lib, glyphs = var_gray[:1], style = var_style}
		_ = raster_op(&hit_var)
		check_raster("hit gray wght 650", &hit_var, true, .Gray8)
		r, s = measure(RASTER_BATCH, raster_op, &hit_var)
		sink ~= s
		append(&rows, Row{"glyph_raster hit, gray, wght 650", r, true, ""})
	}
	raster_misses: {
		miss_lib: tc.Library
		new_library(&miss_lib, {glyph_cache_entries = MISS_CACHE_ENTRIES, glyph_cache_bytes = MISS_CACHE_BYTES})
		defer tc.library_destroy(&miss_lib)
		m_sans := load(&miss_lib, FONT_PATH)
		m_emoji := load(&miss_lib, EMOJI_FONT_PATH)
		m_var := load(&miss_lib, VAR_FONT_PATH)
		if m_sans != sans || m_emoji != emoji || m_var != var_face do fatal("miss library face handles differ")

		miss_gray := Raster_Ctx{lib = &miss_lib, glyphs = gray, style = style}
		check_raster("miss gray", &miss_gray, false, .Gray8)
		r, s = measure(RASTER_BATCH / 10, raster_op, &miss_gray)
		sink ~= s
		append(&rows, Row{"glyph_raster miss, gray", r, true, fmt.aprintf("%d glyphs cycled, cache of %d", len(gray), MISS_CACHE_ENTRIES)})

		miss_color := Raster_Ctx{lib = &miss_lib, glyphs = color, style = style}
		check_raster("miss bgra", &miss_color, false, .BGRA8_Premultiplied)
		r, s = measure(RASTER_BATCH / 100, raster_op, &miss_color)
		sink ~= s
		append(&rows, Row{"glyph_raster miss, bgra", r, true, fmt.aprintf("%d glyphs cycled, cache of %d", len(color), MISS_CACHE_ENTRIES)})

		miss_var := Raster_Ctx{lib = &miss_lib, glyphs = var_gray, style = var_style}
		check_raster("miss gray wght 650", &miss_var, false, .Gray8)
		r, s = measure(RASTER_BATCH / 10, raster_op, &miss_var)
		sink ~= s
		append(&rows, Row{"glyph_raster miss, gray, wght 650", r, true, fmt.aprintf("%d glyphs cycled, cache of %d", len(var_gray), MISS_CACHE_ENTRIES)})
	}

	// Median targets, set by the owner on 2026-12-22 as tight bounds: about 1.5x
	// the slowest median of 6 runs on this Apple machine (Darwin). Measured on
	// macOS only, so other OSes have no target yet. A miss means: make the code
	// faster, do not raise the target.
	Target :: struct {
		name: string,
		ns:   f64,
	}
	targets: []Target
	when ODIN_OS == .Darwin {
		if !allocs_only {
			targets = {
				{"shape_line latin 80, warm", 12_000},
				{"shape_line latin+13 emoji, chain, warm", 11_000},
				{"shape_line latin+13 emoji, system, cold", 1_500_000},
				{"shape_line latin+13 emoji, system, warm", 13_000},
				{"glyph_raster hit, gray", 20},
				{"glyph_raster hit, bgra", 20},
				{"glyph_raster miss, gray", 3_500},
				{"glyph_raster miss, bgra", 105_000},
				// Approved by the owner on 2026-12-22: about 1.5x the slowest median
				// of 6 runs (6756, 18.9, 2157 ns).
				{"shape_line latin 80, wght 650, warm", 10_500},
				{"glyph_raster hit, gray, wght 650", 30},
				{"glyph_raster miss, gray, wght 650", 3_500},
			}
		}
	}

	fmt.printfln("text/core benchmark: %d runs/op, size %.0f px, %s", RUNS, SIZE_PX, ODIN_OS)
	fmt.println("op                                         median ns      max ns  allocs")
	failed := false
	slow := false
	for row in rows {
		// Odin's fmt pads numbers with zeros; pad their text with spaces.
		fmt.printfln("%-42s %10s  %10s  %6s%s%s", row.name, fmt.tprintf("%.1f", row.res.median_ns),
			fmt.tprintf("%.1f", row.res.max_ns), fmt.tprintf("%d", row.res.allocs), "  " if len(row.note) > 0 else "", row.note)
		if row.check && row.res.allocs != 0 {
			fmt.printfln("  FAIL %s: expected 0 allocations after warm-up, got %d", row.name, row.res.allocs)
			failed = true
		}
		found := false
		for t in targets {
			if t.name != row.name do continue
			found = true
			if row.res.median_ns >= t.ns {
				fmt.printfln("  FAIL %s: median %.1f ns, target < %.0f ns; make the code faster, do not raise the target", row.name, row.res.median_ns, t.ns)
				slow = true
			}
		}
		if !found && len(targets) > 0 && !strings.has_prefix(row.name, "shape_line system fallback") {
			fmt.printfln("  FAIL %s: no time target for this op", row.name)
			slow = true
		}
	}
	if sink == 0xdeadbeef_cafebabe do fmt.println(sink)
	fmt.printfln("zero allocations after warm-up: %s", "PASS" if !failed else "FAIL")
	if len(targets) == 0 {
		if allocs_only {
			fmt.printfln("time targets: skipped (--allocs-only)")
		} else {
			fmt.printfln("time targets: none for %v yet (targets were measured on macOS)", ODIN_OS)
		}
	} else {
		fmt.printfln("time targets: %s", "met" if !slow else "MISSED")
	}
	if failed || slow do os.exit(1)
}
