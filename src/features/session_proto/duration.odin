package feature_session_proto

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import "core:time"

parse_duration :: proc(s: string) -> (dur: time.Duration, ok: bool) {
	if len(s) == 0 do return 0, false
	unit_mult: f64
	num_str: string
	switch {
	case strings.has_suffix(s, "ms"):
		unit_mult = 1e6
		num_str = s[:len(s) - 2]
	case strings.has_suffix(s, "s"):
		unit_mult = 1e9
		num_str = s[:len(s) - 1]
	case strings.has_suffix(s, "m"):
		unit_mult = 60.0 * 1e9
		num_str = s[:len(s) - 1]
	case strings.has_suffix(s, "h"):
		unit_mult = 3600.0 * 1e9
		num_str = s[:len(s) - 1]
	case strings.has_suffix(s, "d"):
		unit_mult = 86400.0 * 1e9
		num_str = s[:len(s) - 1]
	case:
		return 0, false
	}
	if len(num_str) == 0 do return 0, false
	val, val_ok := strconv.parse_f64(num_str)
	if !val_ok || math.is_nan(val) || math.is_inf(val, 0) || val <= 0 {
		return 0, false
	}
	ns := val * unit_mult
	if ns < 1.0 || ns > f64(max(i64)) do return 0, false
	return time.Duration(i64(ns)), true
}

format_duration :: proc(d: time.Duration, allocator := context.temp_allocator) -> string {
	ns := i64(d)
	if ns <= 0 do return "0s"
	day_ns: i64 = 86400 * 1e9
	hour_ns: i64 = 3600 * 1e9
	min_ns: i64 = 60 * 1e9
	sec_ns: i64 = 1e9
	ms_ns: i64 = 1e6
	if ns % day_ns == 0 do return fmt.tprintf("%dd", ns / day_ns)
	if ns % hour_ns == 0 do return fmt.tprintf("%dh", ns / hour_ns)
	if ns % min_ns == 0 do return fmt.tprintf("%dm", ns / min_ns)
	if ns % sec_ns == 0 do return fmt.tprintf("%ds", ns / sec_ns)
	if ns % ms_ns == 0 do return fmt.tprintf("%dms", ns / ms_ns)
	return fmt.tprintf("%dns", ns)
}
