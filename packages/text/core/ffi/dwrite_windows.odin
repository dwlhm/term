#+build windows
package text_core_ffi

// DirectWrite COM FFI bindings for packages/text/core (fallback_system on
// Windows). Every GUID, enum value, and vtable slot order is verified against
// the MinGW-w64 v12.0.0 Windows headers (generated from Wine/Windows SDK IDL):
//   - https://raw.githubusercontent.com/mingw-w64/mingw-w64/v12.0.0/mingw-w64-headers/include/dwrite.h
//   - https://raw.githubusercontent.com/mingw-w64/mingw-w64/v12.0.0/mingw-w64-headers/include/dwrite_2.h

import win32 "core:sys/windows"

foreign import dwrite "system:dwrite.lib"

// dwrite.h:309-312
DWRITE_FACTORY_TYPE :: enum u32 {
	SHARED   = 0,
	ISOLATED = 1,
}

// dwrite.h:335-353
DWRITE_FONT_WEIGHT :: enum u32 {
	THIN        = 100,
	EXTRA_LIGHT = 200,
	LIGHT       = 300,
	SEMI_LIGHT  = 350,
	NORMAL      = 400,
	MEDIUM      = 500,
	SEMI_BOLD   = 600,
	BOLD        = 700,
	EXTRA_BOLD  = 800,
	BLACK       = 900,
	EXTRA_BLACK = 950,
}

// dwrite.h:354-366
DWRITE_FONT_STRETCH :: enum u32 {
	UNDEFINED       = 0,
	ULTRA_CONDENSED = 1,
	EXTRA_CONDENSED = 2,
	CONDENSED       = 3,
	SEMI_CONDENSED  = 4,
	NORMAL          = 5,
	SEMI_EXPANDED   = 6,
	EXPANDED        = 7,
	EXTRA_EXPANDED  = 8,
	ULTRA_EXPANDED  = 9,
}

// dwrite.h:367-371
DWRITE_FONT_STYLE :: enum u32 {
	NORMAL  = 0,
	OBLIQUE = 1,
	ITALIC  = 2,
}

// dwrite.h:441-446
DWRITE_READING_DIRECTION :: enum u32 {
	LEFT_TO_RIGHT = 0,
	RIGHT_TO_LEFT = 1,
	TOP_TO_BOTTOM = 2,
	BOTTOM_TO_TOP = 3,
}

// dwrite_2.h:2899
// DEFINE_GUID(IID_IDWriteFactory2, 0x0439fc60, 0xca44, 0x4994, 0x8d,0xee, 0x3a,0x9a,0xf7,0xb7,0x32,0xec);
IID_IDWriteFactory2 := win32.IID{0x0439fc60, 0xca44, 0x4994, {0x8d, 0xee, 0x3a, 0x9a, 0xf7, 0xb7, 0x32, 0xec}}

// dwrite_2.h:409
// DEFINE_GUID(IID_IDWriteFontFallback, 0xefa008f9, 0xf7a1, 0x48bf, 0xb0,0x5c, 0xf2,0x24,0x71,0x3c,0xc0,0xff);
IID_IDWriteFontFallback := win32.IID{0xefa008f9, 0xf7a1, 0x48bf, {0xb0, 0x5c, 0xf2, 0x24, 0x71, 0x3c, 0xc0, 0xff}}

// dwrite.h:4465
// DEFINE_GUID(IID_IDWriteTextAnalysisSource, 0x688e1a58, 0x5094, 0x47c8, 0xad,0xc8, 0xfb,0xce,0xa6,0x0a,0xe9,0x2b);
IID_IDWriteTextAnalysisSource := win32.IID{0x688e1a58, 0x5094, 0x47c8, {0xad, 0xc8, 0xfb, 0xce, 0xa6, 0x0a, 0xe9, 0x2b}}

// dwrite.h:945
// DEFINE_GUID(IID_IDWriteLocalFontFileLoader, 0xb2d9f3ec, 0xc9fe, 0x4a11, 0xa2,0xec, 0xd8,0x62,0x08,0xf7,0xc0,0xa2);
IID_IDWriteLocalFontFileLoader := win32.IID{0xb2d9f3ec, 0xc9fe, 0x4a11, {0xa2, 0xec, 0xd8, 0x62, 0x08, 0xf7, 0xc0, 0xa2}}

// dwrite.h:5508
// HRESULT WINAPI DWriteCreateFactory(DWRITE_FACTORY_TYPE, REFIID, IUnknown**);
@(default_calling_convention = "system")
foreign dwrite {
	DWriteCreateFactory :: proc(
		factoryType: DWRITE_FACTORY_TYPE,
		iid:         win32.REFIID,
		factory:     ^^win32.IUnknown,
	) -> win32.HRESULT ---
}

// Opaque COM interface (passed as nil to MapCharacters for system collection).
IDWriteFontCollection :: struct #raw_union {
	#subtype iunknown: win32.IUnknown,
}

// dwrite.h:879-902 (IDWriteFontFileLoaderVtbl)
IDWriteFontFileLoader :: struct #raw_union {
	#subtype iunknown: win32.IUnknown,
	using vtable:      ^IDWriteFontFileLoader_VTable,
}
IDWriteFontFileLoader_VTable :: struct {
	using iunknown_vtable: win32.IUnknown_VTable,
	CreateStreamFromKey:   rawptr, // slot 3
}

// dwrite.h:971-1014 (IDWriteLocalFontFileLoaderVtbl)
IDWriteLocalFontFileLoader :: struct #raw_union {
	#subtype base: IDWriteFontFileLoader,
	using vtable:  ^IDWriteLocalFontFileLoader_VTable,
}
IDWriteLocalFontFileLoader_VTable :: struct {
	using base_vtable:        IDWriteFontFileLoader_VTable,
	// slot 4
	GetFilePathLengthFromKey: proc "system" (
		this:                     ^IDWriteLocalFontFileLoader,
		fontFileReferenceKey:     rawptr,
		fontFileReferenceKeySize: u32,
		filePathLength:           ^u32,
	) -> win32.HRESULT,
	// slot 5
	GetFilePathFromKey:       proc "system" (
		this:                     ^IDWriteLocalFontFileLoader,
		fontFileReferenceKey:     rawptr,
		fontFileReferenceKeySize: u32,
		filePath:                 [^]win32.WCHAR,
		filePathSize:             u32,
	) -> win32.HRESULT,
	GetLastWriteTimeFromKey:  rawptr, // slot 6
}

// dwrite.h:1094-1127 (IDWriteFontFileVtbl)
IDWriteFontFile :: struct #raw_union {
	#subtype iunknown: win32.IUnknown,
	using vtable:      ^IDWriteFontFile_VTable,
}
IDWriteFontFile_VTable :: struct {
	using iunknown_vtable: win32.IUnknown_VTable,
	// slot 3
	GetReferenceKey:       proc "system" (
		this:                     ^IDWriteFontFile,
		fontFileReferenceKey:     ^rawptr,
		fontFileReferenceKeySize: ^u32,
	) -> win32.HRESULT,
	// slot 4
	GetLoader:             proc "system" (
		this:           ^IDWriteFontFile,
		fontFileLoader: ^^IDWriteFontFileLoader,
	) -> win32.HRESULT,
	Analyze:               rawptr, // slot 5
}

// dwrite.h:1698-1724 (IDWriteFontFaceVtbl)
IDWriteFontFace :: struct #raw_union {
	#subtype iunknown: win32.IUnknown,
	using vtable:      ^IDWriteFontFace_VTable,
}
IDWriteFontFace_VTable :: struct {
	using iunknown_vtable: win32.IUnknown_VTable,
	GetType:               rawptr, // slot 3
	// slot 4
	GetFiles:              proc "system" (
		this:          ^IDWriteFontFace,
		numberOfFiles: ^u32,
		fontFiles:     [^]^IDWriteFontFile,
	) -> win32.HRESULT,
	// slot 5
	GetIndex:              proc "system" (this: ^IDWriteFontFace) -> u32,
}

// dwrite.h:1946-2005 (IDWriteFontVtbl)
IDWriteFont :: struct #raw_union {
	#subtype iunknown: win32.IUnknown,
	using vtable:      ^IDWriteFont_VTable,
}
IDWriteFont_VTable :: struct {
	using iunknown_vtable:   win32.IUnknown_VTable,
	GetFontFamily:           rawptr, // slot 3
	GetWeight:               rawptr, // slot 4
	GetStretch:              rawptr, // slot 5
	GetStyle:                rawptr, // slot 6
	IsSymbolFont:            rawptr, // slot 7
	GetFaceNames:            rawptr, // slot 8
	GetInformationalStrings: rawptr, // slot 9
	GetSimulations:          rawptr, // slot 10
	GetMetrics:              rawptr, // slot 11
	HasCharacter:            rawptr, // slot 12
	// slot 13
	CreateFontFace:          proc "system" (
		this:     ^IDWriteFont,
		fontFace: ^^IDWriteFontFace,
	) -> win32.HRESULT,
}

// dwrite.h:4498-4542 (IDWriteTextAnalysisSourceVtbl)
IDWriteTextAnalysisSource :: struct #raw_union {
	#subtype iunknown: win32.IUnknown,
	using vtable:      ^IDWriteTextAnalysisSource_VTable,
}
IDWriteTextAnalysisSource_VTable :: struct {
	using iunknown_vtable:        win32.IUnknown_VTable,
	// slot 3
	GetTextAtPosition:            proc "system" (
		this:         ^IDWriteTextAnalysisSource,
		textPosition: u32,
		textString:   ^[^]win32.WCHAR,
		textLength:   ^u32,
	) -> win32.HRESULT,
	// slot 4
	GetTextBeforePosition:        proc "system" (
		this:         ^IDWriteTextAnalysisSource,
		textPosition: u32,
		textString:   ^[^]win32.WCHAR,
		textLength:   ^u32,
	) -> win32.HRESULT,
	// slot 5
	GetParagraphReadingDirection: proc "system" (
		this: ^IDWriteTextAnalysisSource,
	) -> DWRITE_READING_DIRECTION,
	// slot 6
	GetLocaleName:                proc "system" (
		this:         ^IDWriteTextAnalysisSource,
		textPosition: u32,
		textLength:   ^u32,
		localeName:   ^[^]win32.WCHAR,
	) -> win32.HRESULT,
	// slot 7
	GetNumberSubstitution:        proc "system" (
		this:               ^IDWriteTextAnalysisSource,
		textPosition:       u32,
		textLength:         ^u32,
		numberSubstitution: ^rawptr,
	) -> win32.HRESULT,
}

// dwrite_2.h:432-463 (IDWriteFontFallbackVtbl)
IDWriteFontFallback :: struct #raw_union {
	#subtype iunknown: win32.IUnknown,
	using vtable:      ^IDWriteFontFallback_VTable,
}
IDWriteFontFallback_VTable :: struct {
	using iunknown_vtable: win32.IUnknown_VTable,
	// slot 3
	MapCharacters:         proc "system" (
		this:               ^IDWriteFontFallback,
		analysisSource:     ^IDWriteTextAnalysisSource,
		textPosition:       u32,
		textLength:         u32,
		baseFontCollection: ^IDWriteFontCollection,
		baseFamilyName:     [^]win32.WCHAR,
		baseWeight:         DWRITE_FONT_WEIGHT,
		baseStyle:          DWRITE_FONT_STYLE,
		baseStretch:        DWRITE_FONT_STRETCH,
		mappedLength:       ^u32,
		mappedFont:         ^^IDWriteFont,
		scale:              ^f32,
	) -> win32.HRESULT,
}

// dwrite_2.h:2946-3157 (IDWriteFactory2Vtbl)
IDWriteFactory2 :: struct #raw_union {
	#subtype iunknown: win32.IUnknown,
	using vtable:      ^IDWriteFactory2_VTable,
}
IDWriteFactory2_VTable :: struct {
	using iunknown_vtable:                 win32.IUnknown_VTable,
	// IDWriteFactory methods (dwrite_2.h:2961-3095, slots 3..23)
	GetSystemFontCollection:               rawptr, // slot 3
	CreateCustomFontCollection:            rawptr, // slot 4
	RegisterFontCollectionLoader:          rawptr, // slot 5
	UnregisterFontCollectionLoader:        rawptr, // slot 6
	CreateFontFileReference:               rawptr, // slot 7
	CreateCustomFontFileReference:         rawptr, // slot 8
	CreateFontFace:                        rawptr, // slot 9
	CreateRenderingParams:                 rawptr, // slot 10
	CreateMonitorRenderingParams:          rawptr, // slot 11
	CreateCustomRenderingParams:           rawptr, // slot 12
	RegisterFontFileLoader:                rawptr, // slot 13
	UnregisterFontFileLoader:              rawptr, // slot 14
	CreateTextFormat:                      rawptr, // slot 15
	CreateTypography:                      rawptr, // slot 16
	GetGdiInterop:                         rawptr, // slot 17
	CreateTextLayout:                      rawptr, // slot 18
	CreateGdiCompatibleTextLayout:         rawptr, // slot 19
	CreateEllipsisTrimmingSign:            rawptr, // slot 20
	CreateTextAnalyzer:                    rawptr, // slot 21
	CreateNumberSubstitution:              rawptr, // slot 22
	CreateGlyphRunAnalysis:                rawptr, // slot 23
	// IDWriteFactory1 methods (dwrite_2.h:3097-3111, slots 24..25)
	GetEudcFontCollection:                 rawptr, // slot 24
	IDWriteFactory1_CreateCustomRendering: rawptr, // slot 25
	// IDWriteFactory2 methods (dwrite_2.h:3113-3154, slot 26+)
	// slot 26
	GetSystemFontFallback:                 proc "system" (
		this:         ^IDWriteFactory2,
		fontFallback: ^^IDWriteFontFallback,
	) -> win32.HRESULT,
}
