package decimal_tests

import "core:testing"
import decimal ".."

@(test)
test_unsigned_is_digits_that_fit :: proc(t: ^testing.T) {
	Case :: struct { s: string, v: u64, ok: bool }
	for c in ([]Case{
		{"0", 0, true},
		{"007", 7, true},
		{"18446744073709551615", max(u64), true},
		{"18446744073709551616", 0, false}, // one past: refused, not wrapped to 0
		{"18446744073709551617", 0, false},
		{"99999999999999999999999", 0, false},
		{"", 0, false},
		{"+1", 0, false},
		{"-1", 0, false},
		{"1_0", 0, false},
		{"_1", 0, false},
		{" 1", 0, false},
		{"1 ", 0, false},
		{"0x10", 0, false},
		{"1e3", 0, false},
		{"١", 0, false}, // a non-ASCII digit
	}) {
		v, ok := decimal.parse_u64(c.s)
		testing.expectf(t, ok == c.ok && v == c.v, "parse_u64(%q) = %v, %v; want %v, %v", c.s, v, ok, c.v, c.ok)
	}
	v32, ok32 := decimal.parse_u32("4294967295")
	testing.expect(t, ok32 && v32 == max(u32), "max(u32) fits a u32")
	_, ok32 = decimal.parse_u32("4294967296")
	testing.expect(t, !ok32, "max(u32) + 1 does not")
}

@(test)
test_signed_is_an_optional_minus_then_digits_that_fit :: proc(t: ^testing.T) {
	Case :: struct { s: string, v: i64, ok: bool }
	for c in ([]Case{
		{"0", 0, true},
		{"-0", 0, true},
		{"42", 42, true},
		{"-42", -42, true},
		{"9223372036854775807", max(i64), true},
		{"9223372036854775808", 0, false},
		{"-9223372036854775808", min(i64), true},
		{"-9223372036854775809", 0, false},
		{"-", 0, false},
		{"--1", 0, false},
		{"+42", 0, false},
		{"4_2", 0, false},
		{"", 0, false},
	}) {
		v, ok := decimal.parse_i64(c.s)
		testing.expectf(t, ok == c.ok && v == c.v, "parse_i64(%q) = %v, %v; want %v, %v", c.s, v, ok, c.v, c.ok)
	}
}
