#+build darwin
package text_core_ffi

// CoreFoundation and CoreText bindings shared by packages/text/core
// (fallback_system) and src/platform/font (Term's font discovery).
// Signatures from the macOS 27.2 SDK headers
// (MacOSX27.2.sdk/System/Library/Frameworks/{CoreFoundation,CoreText}.framework/Headers).
//
// Ownership (Core Foundation "Memory Management Programming Guide", Ownership
// Policy, https://developer.apple.com/library/archive/documentation/CoreFoundation/Conceptual/CFMemoryMgmt/Concepts/Ownership.html):
// "if a function name contains the word "Create" or "Copy", you own the object.
// If a function name contains the word "Get", you do not". Owned objects are
// released with CFRelease.

import "core:c"

foreign import CoreText "system:CoreText.framework"
foreign import CoreFoundation "system:CoreFoundation.framework"

CFTypeRef           :: distinct rawptr
CFStringRef         :: distinct rawptr
CFURLRef            :: distinct rawptr
CFArrayRef          :: distinct rawptr
CTFontRef           :: distinct rawptr
CTFontDescriptorRef :: distinct rawptr
Boolean             :: u8
CFIndex             :: c.long
UniChar             :: u16
CGGlyph             :: u16
CFRange             :: struct {
	location: CFIndex,
	length:   CFIndex,
}

kCFStringEncodingUTF8: u32 : 0x08000100

foreign CoreFoundation {
	CFStringCreateWithCString                :: proc(alloc: rawptr, cStr: cstring, encoding: u32) -> CFStringRef ---
	CFStringCreateWithCharacters             :: proc(alloc: rawptr, chars: [^]UniChar, numChars: CFIndex) -> CFStringRef ---
	CFStringGetCString                       :: proc(theString: CFStringRef, buffer: [^]u8, bufferSize: CFIndex, encoding: u32) -> Boolean ---
	CFRelease                                :: proc(cf: CFTypeRef) ---
	CFURLCreateFromFileSystemRepresentation  :: proc(allocator: rawptr, buffer: [^]u8, bufLen: CFIndex, isDirectory: Boolean) -> CFURLRef ---
	CFURLGetFileSystemRepresentation         :: proc(url: CFURLRef, resolveAgainstBase: Boolean, buffer: [^]u8, maxBufLen: CFIndex) -> Boolean ---
	CFArrayGetCount                          :: proc(theArray: CFArrayRef) -> CFIndex ---
	CFArrayGetValueAtIndex                   :: proc(theArray: CFArrayRef, idx: CFIndex) -> rawptr ---
}

foreign CoreText {
	kCTFontURLAttribute                       : CFStringRef
	CTFontCreateUIFontForLanguage             :: proc(uiType: u32, size: f64, language: CFStringRef) -> CTFontRef ---
	CTFontCreateWithFontDescriptor            :: proc(descriptor: CTFontDescriptorRef, size: f64, transform: rawptr) -> CTFontRef ---
	CTFontCopyPostScriptName                  :: proc(font: CTFontRef) -> CFStringRef ---
	CTFontCopyDefaultCascadeListForLanguages  :: proc(font: CTFontRef, languagePrefList: CFArrayRef) -> CFArrayRef ---
	CTFontDescriptorCopyAttribute             :: proc(descriptor: CTFontDescriptorRef, attribute: CFStringRef) -> CFTypeRef ---
	CTFontDescriptorCreateWithNameAndSize     :: proc(name: CFStringRef, size: f64) -> CTFontDescriptorRef ---
	CTFontCreateForString                     :: proc(currentFont: CTFontRef, str: CFStringRef, range: CFRange) -> CTFontRef ---
	CTFontCopyAttribute                       :: proc(font: CTFontRef, attribute: CFStringRef) -> CFTypeRef ---
	CTFontGetGlyphsForCharacters              :: proc(font: CTFontRef, characters: [^]UniChar, glyphs: [^]CGGlyph, count: CFIndex) -> bool ---
	CTFontManagerCreateFontDescriptorsFromURL :: proc(fileURL: CFURLRef) -> CFArrayRef ---
}
