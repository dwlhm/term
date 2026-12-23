package state_sync_vt

// Styles as SGR and events as the host terminal's own sequences. Texts come
// sanitized from the core (SS26): no control reaches the host.

import "core:encoding/base64"
import "core:strings"
import ss ".."
import cell "../../vt/cell"

// _sgr sets the host to st from a reset.
@(private)
_sgr :: proc(st: ss.Style, out: ^[dynamic]u8) {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "\x1b[0")
	codes := [cell.Style_Flag]string{.Bold = ";1", .Dim = ";2", .Italic = ";3", .Underline = "", .Invert = ";7", .Strike = ";9", .Blink = ";5", .Hidden = ";8"}
	for f in st.flags do strings.write_string(&b, codes[f])
	switch st.underline {
	case .None:   if .Underline in st.flags do strings.write_string(&b, ";4")
	case .Single: strings.write_string(&b, ";4")
	case .Double: strings.write_string(&b, ";4:2")
	case .Curly:  strings.write_string(&b, ";4:3")
	case .Dotted: strings.write_string(&b, ";4:4")
	case .Dashed: strings.write_string(&b, ";4:5")
	}
	if st.overline do strings.write_string(&b, ";53")
	_color(&b, st.fg, 30, 90, 38)
	_color(&b, st.bg, 40, 100, 48)
	switch st.underline_color.kind {
	case .Default:
	case .Palette: strings.write_string(&b, ";58;5;"); strings.write_int(&b, int(st.underline_color.index))
	case .Rgb:     _rgb(&b, 58, st.underline_color.rgb)
	}
	strings.write_byte(&b, 'm')
	append(out, strings.to_string(b))
}

@(private = "file")
_color :: proc(b: ^strings.Builder, c: ss.Color, base, bright, ext: int) {
	switch c.kind {
	case .Default:
	case .Palette:
		switch {
		case c.index < 8:  strings.write_byte(b, ';'); strings.write_int(b, base + int(c.index))
		case c.index < 16: strings.write_byte(b, ';'); strings.write_int(b, bright + int(c.index) - 8)
		case:              strings.write_byte(b, ';'); strings.write_int(b, ext); strings.write_string(b, ";5;"); strings.write_int(b, int(c.index))
		}
	case .Rgb:
		_rgb(b, ext, c.rgb)
	}
}

@(private = "file")
_rgb :: proc(b: ^strings.Builder, ext: int, rgb: [3]u8) {
	strings.write_byte(b, ';'); strings.write_int(b, ext); strings.write_string(b, ";2")
	for x in rgb {
		strings.write_byte(b, ';'); strings.write_int(b, int(x))
	}
}

// _event: a title, notification, clipboard write or bell, as the host has them.
@(private)
_event :: proc(ev: ss.Event, out: ^[dynamic]u8) {
	switch e in ev {
	case ss.Title_Event:     _put(out, "\x1b]2;%s\x1b\\", e.text)
	case ss.Notify_Event:    _put(out, "\x1b]9;%s%s%s\x1b\\", e.title, ": " if e.title != "" && e.body != "" else "", e.body)
	case ss.Clipboard_Event: _put(out, "\x1b]52;c;%s\x1b\\", base64.encode(e.data, allocator = context.temp_allocator))
	case ss.Bell_Event:      append(out, "\x07")
	case ss.Dropped_Event:   // no VT form: the host terminal has nothing to show for it
	case ss.Unknown_Event:
	}
}
