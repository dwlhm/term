package paragraph_demo

// Minimal self-contained example demonstrating packages/text/core and
// packages/text/layout:
//   - Loading a font face from disk (NotoSans-Regular.ttf)
//   - Optional OS font fallback (core.fallback_system)
//   - Multi-span rich paragraph with UAX #14 word wrap, UAX #9 bidi, and
//     OpenType `liga` feature toggling
//   - Hit testing, caret positioning, and selection geometry
//   - Glyph rasterization and LRU glyph cache stats
//   - Zero Odin heap memory leaks verified via mem.Tracking_Allocator

import "core:fmt"
import "core:mem"
import "core:os"
import text_core "../../core"
import text_layout "../../layout"

FONT_PATH :: #directory + "/../../core/tests/fonts/NotoSans-Regular.ttf"

main :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer {
		if len(track.allocation_map) > 0 {
			fmt.eprintfln("LEAK: %d allocations not freed", len(track.allocation_map))
			for _, entry in track.allocation_map {
				fmt.eprintfln("  %v (%d bytes)", entry.location, entry.size)
			}
			os.exit(1)
		}
		if len(track.bad_free_array) > 0 {
			fmt.eprintfln("BAD FREE: %d bad frees", len(track.bad_free_array))
			os.exit(1)
		}
		mem.tracking_allocator_destroy(&track)
	}
	context.allocator = mem.tracking_allocator(&track)

	run_demo()
}

run_demo :: proc() {
	lib: text_core.Library
	if err := text_core.library_init(&lib); err != .None {
		fmt.eprintfln("library_init failed: %v", err)
		os.exit(1)
	}
	defer text_core.library_destroy(&lib)

	face, ferr := text_core.face_load(&lib, FONT_PATH)
	if ferr != .None {
		fmt.eprintfln("face_load(%q) failed: %v", FONT_PATH, ferr)
		os.exit(1)
	}

	// Enable OS font fallback when available (CoreText on macOS, Fontconfig on Linux).
	if sferr := text_core.fallback_system(&lib, face); sferr != .None && sferr != .Unsupported {
		fmt.eprintfln("fallback_system failed: %v", sferr)
		os.exit(1)
	}

	lay: text_layout.Layout
	if err := text_layout.layout_init(&lay); err != .None {
		fmt.eprintfln("layout_init failed: %v", err)
		os.exit(1)
	}
	defer text_layout.layout_destroy(&lay)

	// Three contiguous spans:
	//   0: Latin with standard ligatures enabled (liga=1, e.g. "ffi", "fi")
	//   1: Latin with standard ligatures disabled (liga=0)
	//   2: Mixed RTL Arabic + Latin to exercise UAX #9 bidi and UAX #14 wrapping
	s0 := "Efficient office "
	s1 := "workflow (no-liga: ffi) — "
	s2 := "مرحبا بالعالم — fine typography!"
	text := "Efficient office workflow (no-liga: ffi) — مرحبا بالعالم — fine typography!"

	liga_on := [?]text_core.Feature{{tag = {'l', 'i', 'g', 'a'}, value = 1}}
	liga_off := [?]text_core.Feature{{tag = {'l', 'i', 'g', 'a'}, value = 0}}

	style_liga_on := text_core.Style{
		face     = face,
		size_px  = 18,
		features = liga_on[:],
	}
	style_liga_off := text_core.Style{
		face     = face,
		size_px  = 18,
		features = liga_off[:],
	}
	style_mixed := text_core.Style{
		face    = face,
		size_px = 18,
	}

	off1 := len(s0)
	off2 := off1 + len(s1)
	spans := [?]text_layout.Span{
		{start = 0, end = off1, style = style_liga_on, user_id = 1},
		{start = off1, end = off2, style = style_liga_off, user_id = 2},
		{start = off2, end = len(text), style = style_mixed, user_id = 3},
	}

	opts := text_layout.Paragraph_Options{
		max_width      = 240,
		align          = .Start,
		base_direction = .Auto,
	}
	if err := text_layout.layout_paragraph(&lay, &lib, text, spans[:], opts); err != .None {
		fmt.eprintfln("layout_paragraph failed: %v (core: %v)", err, lay.last_core_error)
		os.exit(1)
	}

	lines := text_layout.layout_lines(&lay)
	fmt.printfln("Paragraph: %d lines, size=%.1fx%.1f px, base_rtl=%v", len(lines), lay.width, lay.height, lay.base_rtl)
	for ln, i in lines {
		rtl_glyphs := 0
		for g in ln.glyphs {
			if g.rtl do rtl_glyphs += 1
		}
		fmt.printfln(
			"  line %d: bytes=[%d..%d) width=%.1f baseline=%.1f glyphs=%d (rtl=%d) text=%q",
			i, ln.start_byte, ln.end_byte, ln.width, ln.baseline_y, len(ln.glyphs), rtl_glyphs,
			text[ln.start_byte:ln.end_byte],
		)
	}

	// Hit test near the start of line 0 and middle of the last line.
	hit0 := text_layout.layout_hit_test(&lay, 36, lines[0].top_y + lines[0].height * 0.5)
	fmt.printfln("Hit (36, %.1f): line=%d byte=%d trailing=%v",
		lines[0].top_y + lines[0].height * 0.5, hit0.line_index, hit0.byte_offset, hit0.trailing)

	// Caret rectangle at the start of span 1 ("workflow").
	caret := text_layout.layout_caret_rect(&lay, off1)
	fmt.printfln("Caret at byte %d: x=%.1f y=%.1f h=%.1f", off1, caret.x, caret.y, caret.h)

	// Selection rectangles spanning across the liga-off span into the RTL Arabic phrase.
	sel_buf: [16]text_layout.Rect
	sel_end := min(len(text), off2 + 12)
	sel := text_layout.layout_selection_rects(&lay, off1, sel_end, sel_buf[:])
	fmt.printfln("Selection [%d..%d): %d visual rect(s)", off1, sel_end, len(sel))
	for r, i in sel {
		fmt.printfln("  rect %d: x=%.1f y=%.1f w=%.1f h=%.1f", i, r.x, r.y, r.w, r.h)
	}

	// Rasterize the first 8 non-empty glyphs and inspect LRU cache stats.
	rasterized := 0
	for ln in lines {
		for lg in ln.glyphs {
			st := spans[lg.span_index].style
			bmp, rerr := text_core.glyph_raster(&lib, lg.glyph, st)
			if rerr != .None {
				fmt.eprintfln("glyph_raster failed: %v", rerr)
				os.exit(1)
			}
			if bmp.width > 0 && bmp.height > 0 {
				if rasterized == 0 {
					fmt.printfln("Sample rasterized glyph: id=%d face=%d %dx%d pitch=%d left=%d top=%d format=%v scale=%.2f",
						lg.glyph_id, lg.face, bmp.width, bmp.height, bmp.pitch, bmp.left, bmp.top, bmp.format, bmp.scale)
				}
				rasterized += 1
				if rasterized >= 8 do break
			}
		}
		if rasterized >= 8 do break
	}

	stats := text_core.library_glyph_cache_stats(&lib)
	fmt.printfln("Glyph cache: count=%d/%d bytes=%d/%d hits=%d misses=%d evictions=%d",
		stats.count, stats.capacity, stats.bytes_used, stats.bytes_capacity, stats.hits, stats.misses, stats.evictions)
}
