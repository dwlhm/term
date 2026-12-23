package feature_control

// The lexer under control_parse_request: words split at spaces, and "…"
// strings (\" and \\ inside) for names with spaces. A quoted token is never a
// keyword or an option.

import "core:strings"
import decimal "../../../packages/decimal"

@(private)
_Lexer :: struct {
	s:   string,
	pos: int,
}

// _take: the next token and whether it was quoted; Missing_Arg at the end.
@(private)
_take :: proc(p: ^_Lexer) -> (text: string, quoted: bool, err: Control_Parse_Error) {
	for p.pos < len(p.s) && p.s[p.pos] == ' ' do p.pos += 1
	if p.pos >= len(p.s) do return "", false, .Missing_Arg
	if p.s[p.pos] != '"' {
		start := p.pos
		for p.pos < len(p.s) && p.s[p.pos] != ' ' do p.pos += 1
		return p.s[start:p.pos], false, .None
	}
	b := strings.builder_make(context.temp_allocator)
	p.pos += 1
	for p.pos < len(p.s) {
		c := p.s[p.pos]
		p.pos += 1
		switch c {
		case '"':
			if p.pos < len(p.s) && p.s[p.pos] != ' ' do return "", false, .Bad_Quote
			return strings.to_string(b), true, .None
		case '\\':
			if p.pos >= len(p.s) || (p.s[p.pos] != '"' && p.s[p.pos] != '\\') do return "", false, .Bad_Quote
			strings.write_byte(&b, p.s[p.pos])
			p.pos += 1
		case:
			strings.write_byte(&b, c)
		}
	}
	return "", false, .Bad_Quote
}

// _peek: whether a token follows.
@(private)
_peek :: proc(p: ^_Lexer) -> (pos: int, more: bool) {
	i := p.pos
	for i < len(p.s) && p.s[i] == ' ' do i += 1
	return i, i < len(p.s)
}

// _flag_next: an unquoted "--" option follows.
@(private)
_flag_next :: proc(p: ^_Lexer) -> bool {
	i, more := _peek(p)
	return more && strings.has_prefix(p.s[i:], "--")
}

// _keyword: the next token, unquoted (Unknown_Verb when quoted).
@(private)
_keyword :: proc(p: ^_Lexer) -> (word: string, err: Control_Parse_Error) {
	text, quoted := _take(p) or_return
	if quoted do return "", .Unknown_Verb
	return text, .None
}

// _name: a new name: a token, where one with a leading '-' must be quoted
// (bare, it reads as a mistyped option such as --aut).
@(private)
_name :: proc(p: ^_Lexer) -> (name: string, err: Control_Parse_Error) {
	text, quoted := _take(p) or_return
	if !quoted && strings.has_prefix(text, "-") do return "", .Bad_Arg
	return text, .None
}

// _arg: the next token, quoted or not.
@(private)
_arg :: proc(p: ^_Lexer) -> (text: string, err: Control_Parse_Error) {
	text, _ = _take(p) or_return
	return
}

_parse_id :: proc(s: string) -> (id: u32, err: Control_Parse_Error) {
	if len(s) == 0 do return 0, .Bad_Id
	v, ok := decimal.parse_u32(s)
	if !ok || v == 0 do return 0, .Bad_Id
	return v, .None
}
