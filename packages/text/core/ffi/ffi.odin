package text_core_ffi

// FreeType 2 and HarfBuzz C FFI bindings shared by packages/text/core and
// src/platform/font. Signatures verified against freetype-2.14.3 and
// harfbuzz-14.5.1 (src/hb-buffer.h, src/hb-font.h, src/hb-ot-layout.h).

import "core:c"

when ODIN_OS == .Darwin {
	foreign import libfreetype "system:freetype"
	foreign import libharfbuzz "system:harfbuzz"
} else when ODIN_OS == .Linux {
	foreign import libfreetype "system:freetype"
	foreign import libharfbuzz "system:harfbuzz"
} else when ODIN_OS == .Windows {
	foreign import libfreetype "system:freetype.lib"
	foreign import libharfbuzz "system:harfbuzz.lib"
}

// -------------------------------------------------------------------------
// FreeType 2 Types and Structures
// -------------------------------------------------------------------------

FT_Library    :: distinct rawptr
FT_Face       :: ^FT_FaceRec
FT_Size       :: ^FT_SizeRec
FT_GlyphSlot  :: ^FT_GlyphSlotRec

FT_Pos        :: c.long
FT_Fixed      :: c.long
FT_F26Dot6    :: c.long
FT_Error      :: c.int
FT_Long       :: c.long
FT_ULong      :: c.ulong
FT_Int        :: c.int
FT_UInt       :: c.uint
FT_Short      :: c.short
FT_UShort     :: c.ushort
FT_String     :: c.char

FT_Vector :: struct {
	x: FT_Pos,
	y: FT_Pos,
}

// freetype VER-2-14-3 include/freetype/fttypes.h:393-398
FT_Matrix :: struct {
	xx, xy: FT_Fixed,
	yx, yy: FT_Fixed,
}

FT_BBox :: struct {
	xMin, yMin: FT_Pos,
	xMax, yMax: FT_Pos,
}

FT_Generic_Finalizer :: #type proc "c" (object: rawptr)
FT_Generic :: struct {
	data:      rawptr,
	finalizer: FT_Generic_Finalizer,
}

FT_Glyph_Metrics :: struct {
	width:        FT_Pos,
	height:       FT_Pos,
	horiBearingX: FT_Pos,
	horiBearingY: FT_Pos,
	horiAdvance:  FT_Pos,
	vertBearingX: FT_Pos,
	vertBearingY: FT_Pos,
	vertAdvance:  FT_Pos,
}

FT_Bitmap :: struct {
	rows:         c.uint,
	width:        c.uint,
	pitch:        c.int,
	_pad0:        u32,
	buffer:       [^]u8,
	num_grays:    c.ushort,
	pixel_mode:   u8,
	palette_mode: u8,
	_pad1:        u32,
	palette:      rawptr,
}

// freetype VER-2-14-3 include/freetype/ftimage.h:351-362 (counts and contour
// end points are unsigned short).
FT_Outline :: struct {
	n_contours: c.ushort,
	n_points:   c.ushort,
	points:     [^]FT_Vector,
	tags:       [^]u8,
	contours:   [^]c.ushort,
	flags:      c.int,
}

FT_GlyphSlotRec :: struct {
	library:           FT_Library,
	face:              FT_Face,
	next:              FT_GlyphSlot,
	glyph_index:       FT_UInt,
	_pad0:             u32,
	generic:           FT_Generic,
	metrics:           FT_Glyph_Metrics,
	linearHoriAdvance: FT_Fixed,
	linearVertAdvance: FT_Fixed,
	advance:           FT_Vector,
	format:            u32,
	_pad1:             u32,
	bitmap:            FT_Bitmap,
	bitmap_left:       FT_Int,
	bitmap_top:        FT_Int,
	outline:           FT_Outline,
	num_subglyphs:     FT_UInt,
	subglyphs:         rawptr,
	control_data:      rawptr,
	control_len:       c.long,
	lsb_delta:         FT_Pos,
	rsb_delta:         FT_Pos,
	other:             rawptr,
	internal:          rawptr,
}

FT_Size_Metrics :: struct {
	x_ppem:      c.ushort,
	y_ppem:      c.ushort,
	_pad0:       u32,
	x_scale:     FT_Fixed,
	y_scale:     FT_Fixed,
	ascender:    FT_Pos,
	descender:   FT_Pos,
	height:      FT_Pos,
	max_advance: FT_Pos,
}

FT_SizeRec :: struct {
	face:     FT_Face,
	generic:  FT_Generic,
	metrics:  FT_Size_Metrics,
	internal: rawptr,
}

FT_Bitmap_Size :: struct {
	height: FT_Short,
	width:  FT_Short,
	size:   FT_Pos,
	x_ppem: FT_Pos,
	y_ppem: FT_Pos,
}

FT_FaceRec :: struct {
	num_faces:           FT_Long,
	face_index:          FT_Long,
	face_flags:          FT_Long,
	style_flags:         FT_Long,
	num_glyphs:          FT_Long,
	family_name:         cstring,
	style_name:          cstring,
	num_fixed_sizes:     FT_Int,
	available_sizes:     [^]FT_Bitmap_Size,
	num_charmaps:        FT_Int,
	charmaps:            rawptr,
	generic:             FT_Generic,
	bbox:                FT_BBox,
	units_per_EM:        c.ushort,
	ascender:            c.short,
	descender:           c.short,
	height:              c.short,
	max_advance_width:   c.short,
	max_advance_height:  c.short,
	underline_position:  c.short,
	underline_thickness: c.short,
	glyph:               FT_GlyphSlot,
	size:                FT_Size,
	charmap:             rawptr,
}

// FreeType Constants
FT_LOAD_DEFAULT                     :: 0x0000
FT_LOAD_NO_SCALE                    :: 1 << 0
FT_LOAD_NO_HINTING                  :: 1 << 1
FT_LOAD_RENDER                      :: 1 << 2
FT_LOAD_NO_BITMAP                   :: 1 << 3
FT_LOAD_VERTICAL_LAYOUT             :: 1 << 4
FT_LOAD_FORCE_AUTOHINT              :: 1 << 5
FT_LOAD_CROP_BITMAP                 :: 1 << 6
FT_LOAD_PEDANTIC                    :: 1 << 7
FT_LOAD_IGNORE_GLOBAL_ADVANCE_WIDTH :: 1 << 9
FT_LOAD_NO_RECURSE                  :: 1 << 10
FT_LOAD_IGNORE_TRANSFORM            :: 1 << 11
FT_LOAD_MONOCHROME                  :: 1 << 12
FT_LOAD_LINEAR_DESIGN               :: 1 << 13
FT_LOAD_NO_AUTOHINT                 :: 1 << 15
FT_LOAD_COLOR                       :: 1 << 20
FT_LOAD_COMPUTE_METRICS             :: 1 << 21
FT_LOAD_BITMAP_METRICS_ONLY         :: 1 << 22

// freetype VER-2-14-3 include/freetype/freetype.h:1413-1430
FT_FACE_FLAG_SCALABLE               :: 1 << 0
FT_FACE_FLAG_FIXED_SIZES            :: 1 << 1
FT_FACE_FLAG_SFNT                   :: 1 << 3
FT_FACE_FLAG_COLOR                  :: 1 << 14
FT_FACE_FLAG_SBIX                   :: 1 << 17

FT_LOAD_TARGET_NORMAL               :: 0 << 16
FT_LOAD_TARGET_LIGHT                :: 1 << 16
FT_LOAD_TARGET_MONO                 :: 2 << 16
FT_LOAD_TARGET_LCD                  :: 3 << 16
FT_LOAD_TARGET_LCD_V                :: 4 << 16

FT_Render_Mode :: enum c.int {
	NORMAL = 0,
	LIGHT  = 1,
	MONO   = 2,
	LCD    = 3,
	LCD_V  = 4,
	MAX,
}

FT_Pixel_Mode :: enum u8 {
	NONE = 0,
	MONO,
	GRAY,
	GRAY2,
	GRAY4,
	LCD,
	LCD_V,
	BGRA,
}

// -------------------------------------------------------------------------
// FreeType 2 C API
// -------------------------------------------------------------------------

@(default_calling_convention="c")
foreign libfreetype {
	FT_Init_FreeType   :: proc(alibrary: ^FT_Library) -> FT_Error ---
	FT_Done_FreeType   :: proc(library: FT_Library) -> FT_Error ---
	FT_New_Face        :: proc(library: FT_Library, filepathname: cstring, face_index: FT_Long, aface: ^FT_Face) -> FT_Error ---
	FT_New_Memory_Face :: proc(library: FT_Library, file_base: [^]u8, file_size: FT_Long, face_index: FT_Long, aface: ^FT_Face) -> FT_Error ---
	FT_Done_Face       :: proc(face: FT_Face) -> FT_Error ---
	FT_Set_Pixel_Sizes :: proc(face: FT_Face, pixel_width: FT_UInt, pixel_height: FT_UInt) -> FT_Error ---
	FT_Set_Char_Size   :: proc(face: FT_Face, char_width: FT_F26Dot6, char_height: FT_F26Dot6, horz_resolution: FT_UInt, vert_resolution: FT_UInt) -> FT_Error ---
	FT_Select_Size     :: proc(face: FT_Face, strike_index: FT_Int) -> FT_Error ---
	FT_Load_Glyph      :: proc(face: FT_Face, glyph_index: FT_UInt, load_flags: i32) -> FT_Error ---
	FT_Load_Char       :: proc(face: FT_Face, char_code: FT_ULong, load_flags: i32) -> FT_Error ---
	FT_Render_Glyph    :: proc(slot: FT_GlyphSlot, render_mode: FT_Render_Mode) -> FT_Error ---
	FT_Get_Char_Index  :: proc(face: FT_Face, charcode: FT_ULong) -> FT_UInt ---
	FT_Select_Charmap  :: proc(face: FT_Face, encoding: u32) -> FT_Error ---
	// freetype VER-2-14-3 include/freetype/freetype.h:4482-4515: "The returned
	// pointer is owned by the face and is destroyed with it."
	FT_Get_Postscript_Name :: proc(face: FT_Face) -> cstring ---
	// freetype VER-2-14-3 include/freetype/freetype.h:4475-4478: "In all cases
	// of failure, the first byte of `buffer` is set to~0"; the name "is always
	// zero-terminated".
	FT_Get_Glyph_Name      :: proc(face: FT_Face, glyph_index: FT_UInt, buffer: [^]u8, buffer_max: FT_UInt) -> FT_Error ---
	// freetype VER-2-14-3 include/freetype/freetype.h:5208-5211
	FT_Library_Version     :: proc(library: FT_Library, amajor, aminor, apatch: ^FT_Int) ---
	// freetype VER-2-14-3 include/freetype/ftoutln.h:125-127
	FT_Outline_Decompose   :: proc(outline: ^FT_Outline, func_interface: ^FT_Outline_Funcs, user: rawptr) -> FT_Error ---
	// freetype VER-2-14-3 include/freetype/freetype.h:3675-3685
	FT_Set_Transform       :: proc(face: FT_Face, mat: ^FT_Matrix, delta: ^FT_Vector) ---
	// freetype VER-2-14-3 include/freetype/ftmm.h:499-501, 478-479: "The design
	// coordinates are 16.16 fractional values for TrueType GX and OpenType Font
	// Variations."
	FT_Set_Var_Design_Coordinates :: proc(face: FT_Face, num_coords: FT_UInt, coords: [^]FT_Fixed) -> FT_Error ---
	// freetype VER-2-14-3 include/freetype/ftmm.h:507-541: "Get the design
	// coordinates of the currently selected interpolated font."
	FT_Get_Var_Design_Coordinates :: proc(face: FT_Face, num_coords: FT_UInt, coords: [^]FT_Fixed) -> FT_Error ---
}

// freetype VER-2-14-3 include/freetype/ftimage.h:522-524, 551-553, 585-588,
// 621-625 (emitters return 0 to continue), 673-683 (FT_Outline_Funcs).
FT_Outline_MoveToFunc  :: #type proc "c" (to: ^FT_Vector, user: rawptr) -> c.int
FT_Outline_LineToFunc  :: #type proc "c" (to: ^FT_Vector, user: rawptr) -> c.int
FT_Outline_ConicToFunc :: #type proc "c" (control: ^FT_Vector, to: ^FT_Vector, user: rawptr) -> c.int
FT_Outline_CubicToFunc :: #type proc "c" (control1: ^FT_Vector, control2: ^FT_Vector, to: ^FT_Vector, user: rawptr) -> c.int

FT_Outline_Funcs :: struct {
	move_to:  FT_Outline_MoveToFunc,
	line_to:  FT_Outline_LineToFunc,
	conic_to: FT_Outline_ConicToFunc,
	cubic_to: FT_Outline_CubicToFunc,
	shift:    c.int,
	delta:    FT_Pos,
}

// -------------------------------------------------------------------------
// HarfBuzz Types and Structures
// -------------------------------------------------------------------------

hb_blob_t     :: distinct rawptr
hb_face_t     :: distinct rawptr
hb_font_t     :: distinct rawptr
hb_buffer_t   :: distinct rawptr
hb_language_t :: distinct rawptr
hb_script_t   :: distinct u32
hb_bool_t     :: c.int
hb_tag_t      :: u32 // HB_TAG(c1,c2,c3,c4): c1 in the high byte (harfbuzz 14.5.1 src/hb-common.h)
hb_ot_name_id_t :: c.uint

// harfbuzz 14.5.1 src/hb-common.h:463-466
hb_variation_t :: struct {
	tag:   hb_tag_t,
	value: f32,
}

// harfbuzz 14.5.1 src/hb-ot-var.h:100 (HB_OT_VAR_AXIS_FLAG_HIDDEN), 125-135
HB_OT_VAR_AXIS_FLAG_HIDDEN :: 0x00000001
hb_ot_var_axis_info_t :: struct {
	axis_index:    c.uint,
	tag:           hb_tag_t,
	name_id:       hb_ot_name_id_t,
	flags:         u32,
	min_value:     f32,
	default_value: f32,
	max_value:     f32,
	reserved:      c.uint,
}

hb_direction_t :: enum c.int {
	INVALID = 0,
	LTR     = 4,
	RTL     = 5,
	TTB     = 6,
	BTT     = 7,
}

// harfbuzz 14.5.1 src/hb-buffer.h:461-467
hb_buffer_cluster_level_t :: enum c.int {
	MONOTONE_GRAPHEMES  = 0,
	MONOTONE_CHARACTERS = 1,
	CHARACTERS          = 2,
	GRAPHEMES           = 3,
}

hb_glyph_info_t :: struct {
	codepoint: u32, // shaped glyph ID
	mask:      u32,
	cluster:   u32,
	var1:      u32,
	var2:      u32,
}

hb_glyph_position_t :: struct {
	x_advance: i32,
	y_advance: i32,
	x_offset:  i32,
	y_offset:  i32,
	var:       u32,
}

hb_feature_t :: struct {
	tag:   u32,
	value: u32,
	start: c.uint,
	end:   c.uint,
}

// -------------------------------------------------------------------------
// HarfBuzz C API
// -------------------------------------------------------------------------

@(default_calling_convention="c")
foreign libharfbuzz {
	hb_buffer_create                   :: proc() -> hb_buffer_t ---
	hb_buffer_destroy                  :: proc(buffer: hb_buffer_t) ---
	hb_buffer_reset                    :: proc(buffer: hb_buffer_t) ---
	hb_buffer_pre_allocate             :: proc(buffer: hb_buffer_t, size: c.uint) -> hb_bool_t ---
	hb_buffer_add_utf8                 :: proc(buffer: hb_buffer_t, text: [^]u8, text_length: c.int, item_offset: c.uint, item_length: c.int) ---
	hb_buffer_add_codepoints           :: proc(buffer: hb_buffer_t, text: [^]u32, text_length: c.int, item_offset: c.uint, item_length: c.int) ---
	hb_buffer_set_direction            :: proc(buffer: hb_buffer_t, direction: hb_direction_t) ---
	hb_buffer_set_script               :: proc(buffer: hb_buffer_t, script: hb_script_t) ---
	hb_buffer_set_language             :: proc(buffer: hb_buffer_t, language: hb_language_t) ---
	hb_buffer_set_cluster_level        :: proc(buffer: hb_buffer_t, cluster_level: hb_buffer_cluster_level_t) ---
	hb_buffer_guess_segment_properties :: proc(buffer: hb_buffer_t) ---
	hb_buffer_get_length               :: proc(buffer: hb_buffer_t) -> c.uint ---
	hb_buffer_get_glyph_infos          :: proc(buffer: hb_buffer_t, length: ^c.uint) -> [^]hb_glyph_info_t ---
	hb_buffer_get_glyph_positions      :: proc(buffer: hb_buffer_t, length: ^c.uint) -> [^]hb_glyph_position_t ---

	hb_ft_font_create                  :: proc(ft_face: FT_Face, destroy: rawptr) -> hb_font_t ---
	hb_ft_font_create_referenced       :: proc(ft_face: FT_Face) -> hb_font_t ---
	hb_ft_font_changed                 :: proc(font: hb_font_t) ---
	hb_font_destroy                    :: proc(font: hb_font_t) ---
	hb_font_get_glyph_h_advance        :: proc(font: hb_font_t, glyph: u32) -> i32 ---
	hb_shape                           :: proc(font: hb_font_t, buffer: hb_buffer_t, features: [^]hb_feature_t, num_features: c.uint) ---
	// harfbuzz 14.5.1 src/hb-version.h:85
	hb_version_string                  :: proc() -> cstring ---
	// harfbuzz 14.5.1 src/hb-ft.h:141: refreshes the FT_Face from the hb_font
	// (size and variation coordinates) now instead of on the next callback.
	hb_ft_hb_font_changed              :: proc(font: hb_font_t) -> hb_bool_t ---

	// harfbuzz 14.5.1 src/hb-font.h:1167, src/hb-face.h:138, src/hb-blob.h:127,153
	hb_font_get_face                   :: proc(font: hb_font_t) -> hb_face_t ---
	hb_face_reference_table            :: proc(face: hb_face_t, tag: hb_tag_t) -> hb_blob_t ---
	hb_blob_get_data                   :: proc(blob: hb_blob_t, length: ^c.uint) -> [^]u8 ---
	hb_blob_destroy                    :: proc(blob: hb_blob_t) ---

	// harfbuzz 14.5.1 src/hb-font.h:1242
	hb_font_set_variations             :: proc(font: hb_font_t, variations: [^]hb_variation_t, variations_length: c.uint) ---
	// harfbuzz 14.5.1 src/hb-ot-var.h:89,138,154,157,165
	hb_ot_var_get_axis_count           :: proc(face: hb_face_t) -> c.uint ---
	hb_ot_var_get_axis_infos           :: proc(face: hb_face_t, start_offset: c.uint, axes_count: ^c.uint, axes_array: [^]hb_ot_var_axis_info_t) -> c.uint ---
	hb_ot_var_get_named_instance_count :: proc(face: hb_face_t) -> c.uint ---
	hb_ot_var_named_instance_get_subfamily_name_id :: proc(face: hb_face_t, instance_index: c.uint) -> hb_ot_name_id_t ---
	hb_ot_var_named_instance_get_design_coords :: proc(face: hb_face_t, instance_index: c.uint, coords_length: ^c.uint, coords: [^]f32) -> c.uint ---
	// harfbuzz 14.5.1 src/hb-ot-name.h:141-145; src/hb-ot-name.cc:112: "If
	// @language is #HB_LANGUAGE_INVALID, English ("en") is assumed."
	hb_ot_name_get_utf8                :: proc(face: hb_face_t, name_id: hb_ot_name_id_t, language: hb_language_t, text_size: ^c.uint, text: [^]u8) -> c.uint ---
	// harfbuzz 14.5.1 src/hb-ot-metrics.h:119, src/hb-ot-metrics.cc:396-399: the
	// MVAR delta of metrics_tag at the font's current coordinates, in font units.
	hb_ot_metrics_get_variation        :: proc(font: hb_font_t, metrics_tag: hb_tag_t) -> f32 ---

	// harfbuzz 14.5.1 src/hb-ot-layout.h:176-181
	hb_ot_layout_get_ligature_carets   :: proc(
		font: hb_font_t,
		direction: hb_direction_t,
		glyph: u32,
		start_offset: c.uint,
		caret_count: ^c.uint,
		caret_array: [^]i32,
	) -> c.uint ---
}
