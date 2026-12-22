#+build linux
package text_core_ffi

// Fontconfig bindings for packages/text/core (fallback_system) and
// src/platform/font (Term's per-code-point discovery). Signatures and
// constants from fontconfig 2.18.3 (the version flake.lock pins):
// https://gitlab.freedesktop.org/fontconfig/fontconfig/-/raw/2.18.3/fontconfig/fontconfig.h.in
// Ownership rules are quoted from the same tag's doc/*.fncs next to each call.

import "core:c"

foreign import libfontconfig "system:fontconfig"

FcBool    :: c.int // fontconfig.h.in:48 "typedef int FcBool;"
FcChar8   :: u8
FcChar32  :: c.uint
FcPattern :: struct {}
FcCharSet :: struct {}
FcConfig  :: struct {}

FcTrue  :: FcBool(1)
FcFalse :: FcBool(0)

// fontconfig.h.in:279-285
FcResult :: enum c.int {
	Match,
	NoMatch,
	TypeMismatch,
	NoId,
	OutOfMemory,
}

// fontconfig.h.in:335-341
FcMatchKind :: enum c.int {
	Pattern,
	Font,
	Scan,
}

// fontconfig.h.in:321-325
FcFontSet :: struct {
	nfont: c.int,
	sfont: c.int,
	fonts: [^]^FcPattern,
}

// fontconfig.h.in:89-120
FC_FAMILY  :: cstring("family")  // String
FC_FILE    :: cstring("file")    // String
FC_INDEX   :: cstring("index")   // Int
FC_COLOR   :: cstring("color")   // Bool
FC_CHARSET :: cstring("charset") // CharSet

@(default_calling_convention = "c")
foreign libfontconfig {
	// doc/fcinit.fncs: "Loads the default configuration file and the fonts
	// referenced therein and sets the default configuration to that result.
	// ... If the default configuration has already been loaded, this routine
	// does nothing and returns FcTrue."
	FcInit :: proc() -> FcBool ---

	// doc/fcpattern.fncs: FcPatternCreate "Creates a pattern with no
	// properties"; FcPatternDestroy "Decrement the pattern reference count. If
	// all references are gone, destroys the pattern, in the process destroying
	// all related values."
	FcPatternCreate  :: proc() -> ^FcPattern ---
	FcPatternDestroy :: proc(p: ^FcPattern) ---

	// doc/fcpattern.fncs FcPatternAdd: "value is saved (with FcValueSave) when
	// inserted into the pattern so that the library retains no reference to any
	// application-supplied data structure." The typed FcPatternAdd* are
	// "convenience functions that insert objects of the specified type".
	FcPatternAddString  :: proc(p: ^FcPattern, object: cstring, s: [^]FcChar8) -> FcBool ---
	FcPatternAddCharSet :: proc(p: ^FcPattern, object: cstring, cs: ^FcCharSet) -> FcBool ---
	FcPatternAddBool    :: proc(p: ^FcPattern, object: cstring, b: FcBool) -> FcBool ---

	// doc/fcpattern.fncs FcPatternGet-Type: "Note that these (like
	// FcPatternGet) do not make a copy of any data structure referenced by the
	// return value."
	FcPatternGetString  :: proc(p: ^FcPattern, object: cstring, n: c.int, s: ^[^]FcChar8) -> FcResult ---
	FcPatternGetInteger :: proc(p: ^FcPattern, object: cstring, n: c.int, i: ^c.int) -> FcResult ---
	FcPatternGetCharSet :: proc(p: ^FcPattern, object: cstring, n: c.int, cs: ^^FcCharSet) -> FcResult ---
	FcPatternGetBool    :: proc(p: ^FcPattern, object: cstring, n: c.int, b: ^FcBool) -> FcResult ---

	// doc/fccharset.fncs: FcCharSetCreate "allocates and initializes a new
	// empty character set object"; FcCharSetDestroy "decrements the reference
	// count fcs. If the reference count becomes zero, all memory referenced is
	// freed."; FcCharSetAddChar "returning FcFalse on failure";
	// FcCharSetHasChar "Returns whether fcs contains the char ucs4."
	FcCharSetCreate  :: proc() -> ^FcCharSet ---
	FcCharSetDestroy :: proc(fcs: ^FcCharSet) ---
	FcCharSetAddChar :: proc(fcs: ^FcCharSet, ucs4: FcChar32) -> FcBool ---
	FcCharSetHasChar :: proc(fcs: ^FcCharSet, ucs4: FcChar32) -> FcBool ---

	// doc/fcconfig.fncs FcConfigSubstitute: "Returns FcFalse if the
	// substitution cannot be performed (due to allocation failure). ... If
	// config is NULL, the current configuration is used."
	FcConfigSubstitute  :: proc(config: ^FcConfig, p: ^FcPattern, kind: FcMatchKind) -> FcBool ---
	// doc/fcpattern.fncs FcDefaultSubstitute: "Supplies default values for
	// underspecified font patterns".
	FcDefaultSubstitute :: proc(pattern: ^FcPattern) ---

	// doc/fcconfig.fncs FcFontSort: "Returns the list of fonts sorted by
	// closeness to p. ... This function should be called only after
	// FcConfigSubstitute and FcDefaultSubstitute have been called for p ...
	// The returned FcFontSet references FcPattern structures which may be
	// shared by the return value from multiple FcFontSort calls, applications
	// must not modify these patterns. ... The FcFontSet returned by FcFontSort
	// is destroyed by calling FcFontSetDestroy. If config is NULL, the current
	// configuration is used."
	FcFontSort :: proc(config: ^FcConfig, p: ^FcPattern, trim: FcBool, csp: ^^FcCharSet, result: ^FcResult) -> ^FcFontSet ---
	// doc/fcfontset.fncs: "Destroys a font set. Note that this destroys any
	// referenced patterns as well."
	FcFontSetDestroy :: proc(s: ^FcFontSet) ---
}
