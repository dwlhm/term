package text_core

// Line metrics (TC6), chosen per font from the OpenType tables, not from
// FreeType's FT_Face.ascender:
//
//   1. OS/2 present and fsSelection bit 7 (USE_TYPO_METRICS) set: sTypoAscender,
//      sTypoDescender, sTypoLineGap. OpenType OS/2 (learn.microsoft.com/en-us/
//      typography/opentype/spec/os2, 2024-05-29), fsSelection bit 7: "If set, it
//      is strongly recommended that applications use OS/2.sTypoAscender -
//      OS/2.sTypoDescender + OS/2.sTypoLineGap as the default line spacing for
//      this font."
//   2. Otherwise hhea ascender, descender, lineGap.
//   3. When the hhea ascender and descender are both zero and OS/2 is present:
//      sTypo* if sTypoAscender or sTypoDescender is non-zero, else usWinAscent,
//      -usWinDescent with no line gap.
//
// Steps 1-3 are the order of freetype VER-2-14-3 src/sfnt/sfobjs.c:1370-1377:
//   "1. If the OS/2 table exists and the fsSelection bit 7 is set
//       (USE_TYPO_METRICS), trust the font and use the sTypo* metrics.
//    2. Otherwise, use the `hhea' table's metrics.
//    3. If they are zero and the OS/2 table exists,
//       1. use the OS/2 table's sTypo* metrics if they are non-zero.
//       2. Otherwise, use the OS/2 table's usWin* metrics."
// with "zero" and "non-zero" as its code tests them (sfobjs.c:1380-1410:
// `!( root->ascender || root->descender )`, `sTypoAscender || sTypoDescender`,
// usWin height = ascender - descender). The choice is made on the font's own
// table values, as FreeType makes it when the face is loaded, so it does not
// change between instances of a variable font. Values keep the font's signs.
//
// An OS/2 table shorter than its version-0 fields (78 bytes, through
// usWinDescent) counts as missing, as in FreeType (src/sfnt/ttload.c:1174
// `FT_FRAME_START( 78 )`; sfobjs.c:1002-1007 "we treat the table as missing if
// there are any errors"); so does an hhea table shorter than its 36 bytes
// (src/sfnt/ttmtx.c:141), whose values then count as zero.
//
// The OS/2 / hhea rule applies to scalable SFNT faces and sbix faces, matching
// FreeType (freetype VER-2-14-3 src/sfnt/sfobjs.c:1332-1333:
// `if ( FT_IS_SCALABLE( root ) || FT_HAS_SBIX( root ) )`).
//
// Bitmap-only SFNT faces without sbix (e.g. CBDT/CBLC color emoji, EBDT/EBLC):
// the OpenType CBLC/EBLC tables define per-strike horizontal line metrics in
// `BitmapSize.hori` (`SbitLineMetrics`: `int8 ascender`, `int8 descender`;
// learn.microsoft.com/en-us/typography/opentype/spec/cblc and /eblc,
// 2024-05-30). FreeType loads the selected strike's `SbitLineMetrics` into
// `FT_Face.size.metrics` in `tt_size_select` -> `tt_face_load_strike_metrics`
// (freetype VER-2-14-3 src/truetype/ttdriver.c:329-337,
// src/sfnt/ttsbit.c:281-394, sanitizing positive descenders and zero metrics).
// text/core scales those strike metrics by `strike_scale` (= size_px / strike_px)
// and reports `Metric_Source.Strike` (while still populating `typo`/`hhea`/`win`
// from the font's tables if present).
//
// Non-SFNT faces (Type 1, BDF, PCF, FNT): have no OpenType OS/2 or hhea tables.
// text/core uses the format's native metrics as FreeType reads them:
//   - Scalable non-SFNT (e.g. Type 1, src/type1/t1objs.c:485-490):
//     `FT_Face.ascender`/`descender`/`height` scaled by `size_px / units_per_EM`.
//   - Fixed-size bitmap non-SFNT (e.g. BDF `BDF_Size_Select`
//     src/bdf/bdfdrivr.c:736-749, PCF `PCF_Size_Select`
//     src/pcf/pcfdrivr.c:398-411, `FT_Select_Metrics`
//     src/base/ftobjs.c:3205-3236): `FT_Face.size.metrics` scaled by
//     `strike_scale`.
// Reported as `Metric_Source.Native`.
//
// Variable fonts: the MVAR deltas at the style's coordinates are added as
// HarfBuzz 14.5.1 adds them (src/hb-ot-metrics.cc:60-89,
// _hb_ot_metrics_get_position_common: `face->table.TABLE->ATTR + GET_VAR` with
// GET_VAR the MVAR delta of the metric's tag): 'hasc', 'hdsc', 'hlgp' to both
// the sTypo* and the hhea set, and (hb-ot-metrics.cc:151,161-162) 'hcla',
// 'hcld' to usWinAscent and usWinDescent. FreeType applies the same three
// deltas to whichever set it chose (src/truetype/ttgxvar.c:1697-1737).

import "core:c"
import "ffi"

Metric_Source :: enum u8 {
	Typo,   // OS/2 sTypoAscender, sTypoDescender, sTypoLineGap
	Hhea,   // hhea ascender, descender, lineGap
	Win,    // OS/2 usWinAscent, -usWinDescent, no line gap
	Strike, // SFNT bitmap-only strike metrics (CBLC/EBLC SbitLineMetrics)
	Native, // Non-SFNT format's own metrics as FreeType reads them (Type 1, BDF, PCF, FNT)
}

// Line_Metrics are px at the style's size, y growing upward (ascent above the
// baseline is positive, descent below it is usually negative).
Line_Metrics :: struct {
	ascent:   f32,
	descent:  f32,
	line_gap: f32,
}

// Face_Metrics holds the three sets of a face, each with the MVAR deltas of the
// style's variation coordinates, and the set the rule above picks.
Face_Metrics :: struct {
	typo:        Line_Metrics, // zero when the face has no OS/2 table
	hhea:        Line_Metrics, // zero when the face has no hhea table
	win:         Line_Metrics, // zero when the face has no OS/2 table; line_gap is always 0
	has_os2:     bool,
	has_hhea:    bool,
	source:      Metric_Source,
	// The picked set, as Line reports it: line_height = ascent - descent + line_gap.
	ascent:      f32,
	descent:     f32,
	line_height: f32,
}

// Unit_Metrics are the table values in font units, read once at face_load.
@(private)
Unit_Metrics :: struct {
	units_per_em: f32,
	has_os2:      bool,
	has_hhea:     bool,
	source:       Metric_Source,
	has_mvar:     bool,
	typo_asc, typo_desc, typo_gap: i16,
	win_asc, win_desc: u16,
	hhea_asc, hhea_desc, hhea_gap: i16,
}

@(private = "file")
OS2_MIN_BYTES :: 78
@(private = "file")
HHEA_BYTES :: 36
@(private = "file")
HEAD_BYTES :: 54 // unitsPerEm at offset 18

@(private)
_tag :: proc "contextless" (s: string) -> ffi.hb_tag_t {
	return ffi.hb_tag_t(s[0]) << 24 | ffi.hb_tag_t(s[1]) << 16 | ffi.hb_tag_t(s[2]) << 8 | ffi.hb_tag_t(s[3])
}

@(private = "file")
_be_u16 :: proc "contextless" (b: [^]u8, off: int) -> u16 {
	return u16(b[off]) << 8 | u16(b[off + 1])
}

// _read_unit_metrics reads OS/2, hhea and the presence of MVAR from an SFNT
// face's own table data (hb_face_reference_table of an hb-ft face loads the
// table from the font file, not FreeType's variation-adjusted copy).
// For non-SFNT faces it returns source = .Native without reading SFNT tables;
// for bitmap-only SFNT faces without sbix (e.g. CBDT/CBLC) it still reads
// OS/2 and hhea if present so Face_Metrics can report them, and sets
// source = .Strike.
@(private)
_read_unit_metrics :: proc(ft_face: ffi.FT_Face, hb_font: ffi.hb_font_t) -> (m: Unit_Metrics, err: Error) {
	if ft_face.face_flags & ffi.FT_FACE_FLAG_SFNT == 0 {
		m.source = .Native
		return m, .None
	}

	is_bitmap_strike_only :=
		(ft_face.face_flags & ffi.FT_FACE_FLAG_SCALABLE) == 0 &&
		(ft_face.face_flags & ffi.FT_FACE_FLAG_SBIX) == 0

	face := ffi.hb_font_get_face(hb_font)

	head := ffi.hb_face_reference_table(face, _tag("head"))
	defer ffi.hb_blob_destroy(head)
	head_len: c.uint
	head_data := ffi.hb_blob_get_data(head, &head_len)
	if head_data == nil || head_len < HEAD_BYTES {
		if is_bitmap_strike_only {
			m.source = .Strike
			return m, .None
		}
		return {}, .Invalid_Font
	}
	units_per_em := _be_u16(head_data, 18)
	if units_per_em == 0 {
		if is_bitmap_strike_only {
			m.source = .Strike
			return m, .None
		}
		return {}, .Invalid_Font
	}
	m.units_per_em = f32(units_per_em)

	os2 := ffi.hb_face_reference_table(face, _tag("OS/2"))
	defer ffi.hb_blob_destroy(os2)
	os2_len: c.uint
	os2_data := ffi.hb_blob_get_data(os2, &os2_len)
	if os2_data != nil && os2_len >= OS2_MIN_BYTES {
		m.has_os2 = true
		fs_selection := _be_u16(os2_data, 62)
		m.typo_asc = i16(_be_u16(os2_data, 68))
		m.typo_desc = i16(_be_u16(os2_data, 70))
		m.typo_gap = i16(_be_u16(os2_data, 72))
		m.win_asc = _be_u16(os2_data, 74)
		m.win_desc = _be_u16(os2_data, 76)
		use_typo := fs_selection & (1 << 7) != 0
		m.source = .Typo if use_typo else .Hhea
	} else {
		m.source = .Hhea
	}

	hhea := ffi.hb_face_reference_table(face, _tag("hhea"))
	defer ffi.hb_blob_destroy(hhea)
	hhea_len: c.uint
	hhea_data := ffi.hb_blob_get_data(hhea, &hhea_len)
	if hhea_data != nil && hhea_len >= HHEA_BYTES {
		m.has_hhea = true
		m.hhea_asc = i16(_be_u16(hhea_data, 4))
		m.hhea_desc = i16(_be_u16(hhea_data, 6))
		m.hhea_gap = i16(_be_u16(hhea_data, 8))
	}

	if is_bitmap_strike_only {
		m.source = .Strike
		return m, .None
	}

	if m.source == .Hhea && m.hhea_asc == 0 && m.hhea_desc == 0 && m.has_os2 {
		m.source = .Typo if m.typo_asc != 0 || m.typo_desc != 0 else .Win
	}

	mvar := ffi.hb_face_reference_table(face, _tag("MVAR"))
	defer ffi.hb_blob_destroy(mvar)
	mvar_len: c.uint
	_ = ffi.hb_blob_get_data(mvar, &mvar_len)
	m.has_mvar = mvar_len > 0
	return m, .None
}

// _scale_metrics computes Face_Metrics in px for size_px from entry's tables
// (with MVAR deltas at hb_font's current variation coordinates) or, for
// .Strike and .Native faces, from FreeType's strike / native metrics after
// _set_face_size has selected the size.
@(private)
_scale_metrics :: proc(entry: ^Face_Entry, size_px: f32) -> Face_Metrics {
	u := &entry.units
	fm := Face_Metrics{
		has_os2  = u.has_os2,
		has_hhea = u.has_hhea,
		source   = u.source,
	}

	if u.units_per_em > 0 {
		asc_d, desc_d, gap_d, win_asc_d, win_desc_d: f32
		if u.has_mvar {
			asc_d = ffi.hb_ot_metrics_get_variation(entry.hb_font, _tag("hasc"))
			desc_d = ffi.hb_ot_metrics_get_variation(entry.hb_font, _tag("hdsc"))
			gap_d = ffi.hb_ot_metrics_get_variation(entry.hb_font, _tag("hlgp"))
			win_asc_d = ffi.hb_ot_metrics_get_variation(entry.hb_font, _tag("hcla"))
			win_desc_d = ffi.hb_ot_metrics_get_variation(entry.hb_font, _tag("hcld"))
		}
		s := size_px / u.units_per_em
		if u.has_os2 {
			fm.typo = {(f32(u.typo_asc) + asc_d) * s, (f32(u.typo_desc) + desc_d) * s, (f32(u.typo_gap) + gap_d) * s}
			fm.win = {(f32(u.win_asc) + win_asc_d) * s, -(f32(u.win_desc) + win_desc_d) * s, 0}
		}
		if u.has_hhea {
			fm.hhea = {(f32(u.hhea_asc) + asc_d) * s, (f32(u.hhea_desc) + desc_d) * s, (f32(u.hhea_gap) + gap_d) * s}
		}
	}

	switch u.source {
	case .Typo:
		fm.ascent = fm.typo.ascent
		fm.descent = fm.typo.descent
		fm.line_height = fm.typo.ascent - fm.typo.descent + fm.typo.line_gap
	case .Hhea:
		fm.ascent = fm.hhea.ascent
		fm.descent = fm.hhea.descent
		fm.line_height = fm.hhea.ascent - fm.hhea.descent + fm.hhea.line_gap
	case .Win:
		fm.ascent = fm.win.ascent
		fm.descent = fm.win.descent
		fm.line_height = fm.win.ascent - fm.win.descent + fm.win.line_gap
	case .Strike:
		sm := entry.ft_face.size.metrics
		fm.ascent = (f32(sm.ascender) / 64.0) * entry.strike_scale
		fm.descent = (f32(sm.descender) / 64.0) * entry.strike_scale
		fm.line_height = (f32(sm.height) / 64.0) * entry.strike_scale
		if fm.line_height == 0 {
			fm.line_height = fm.ascent - fm.descent
		}
	case .Native:
		ft_face := entry.ft_face
		if (ft_face.face_flags & ffi.FT_FACE_FLAG_SCALABLE) != 0 && ft_face.units_per_EM > 0 {
			s := size_px / f32(ft_face.units_per_EM)
			fm.ascent = f32(ft_face.ascender) * s
			fm.descent = f32(ft_face.descender) * s
			fm.line_height = f32(ft_face.height) * s if ft_face.height != 0 else fm.ascent - fm.descent
		} else {
			sm := ft_face.size.metrics
			fm.ascent = (f32(sm.ascender) / 64.0) * entry.strike_scale
			fm.descent = (f32(sm.descender) / 64.0) * entry.strike_scale
			fm.line_height = (f32(sm.height) / 64.0) * entry.strike_scale
			if fm.line_height == 0 {
				fm.line_height = fm.ascent - fm.descent
			}
		}
	}
	return fm
}
