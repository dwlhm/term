package terminal_extension

// OSC 8403 — Program Icon Protocol (Famili 84xx).
// Follows the OSC 8400 query/version pattern. A program first transmits an
// image via the Kitty Graphics Protocol (without placing it, e.g. a=t,i=7,
// f=100,q=2;<png>), then binds that image id as its icon:
//   OSC 8403 ; ?           -> reply OSC 8403 ; ?1;icon=1
//   OSC 8403 ; 1 ; S ; <id> -> set icon to KGP image <id> (positive u32)
//   OSC 8403 ; 1 ; C        -> clear icon
//
// Zero prior graphical-icon OSC exists in xterm (OSC 0/1/2 carry text names
// only: xterm ctlseqs) or iTerm2 (OSC 1337 is inline images only). KGP
// strictly separates transmit (a=t) from display (a=p) and may evict unplaced
// images under storage pressure (kitty graphics-protocol docs), so Term pins
// the id in core and copies the first frame in the viewer.

import decimal "../../decimal"
import "core:strings"

OSC_PROGRAM_ICON :: 8403
OSC_ICON_SUPPORTED_BODY :: "8403;?1;icon=1"

Osc_Icon_Op :: enum u8 {
	Clear = 0,
	Set   = 1,
}

Osc_Icon_Command :: struct {
	is_probe: bool,
	op:       Osc_Icon_Op,
	image_id: u32,
}

// osc_icon_parse parses an OSC 8403 payload with zero heap allocations.
osc_icon_parse :: proc(payload: string) -> (cmd: Osc_Icon_Command, ok: bool) {
	if len(payload) == 0 do return {}, false
	if payload == "?" {
		return Osc_Icon_Command{is_probe = true}, true
	}
	rest := payload
	ver_tok, has_ver := _next_icon_field(&rest)
	if !has_ver || ver_tok != "1" do return {}, false
	op_tok, has_op := _next_icon_field(&rest)
	if !has_op do return {}, false
	switch op_tok {
	case "C":
		if len(rest) != 0 do return {}, false
		return Osc_Icon_Command{op = .Clear}, true
	case "S":
		id_tok, has_id := _next_icon_field(&rest)
		if !has_id || len(id_tok) == 0 || len(rest) != 0 do return {}, false
		val, val_ok := decimal.parse_u32(id_tok)
		if !val_ok || val == 0 do return {}, false
		return Osc_Icon_Command{op = .Set, image_id = val}, true
	}
	return {}, false
}

@(private = "file")
_next_icon_field :: proc(rest: ^string) -> (tok: string, ok: bool) {
	s := rest^
	if len(s) == 0 do return "", false
	idx := strings.index_byte(s, ';')
	if idx < 0 {
		rest^ = ""
		return s, true
	}
	tok = s[:idx]
	rest^ = s[idx + 1:]
	return tok, true
}
