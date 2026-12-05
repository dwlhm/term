package state_sync

import "core:strconv"
import "core:strings"

// Copy and search run in the client (D8, Q2); the parts that are easy to get
// wrong (joining wrapped rows, trailing blanks, wide characters, grapheme
// clusters) live here once so every client gets them right. History budgets
// are sizes, not row counts.

Pos :: struct {
	line: Line,
	col:  int, // cell column
}

Selection :: struct {
	from, to: Pos, // inclusive, from <= to
	block:    bool, // rectangle instead of a stream
}

Match :: struct {
	from, to: Pos, // inclusive cells
}

// text_of: the text a selection covers in rows (sorted by line). A wrapped row
// joins the next without a newline; trailing blanks of a row are dropped.
text_of :: proc(rows: []Row, sel: Selection, allocator := context.allocator) -> (string, Error) {
	return "", .Not_Implemented
}

// search: every match of pattern (plain text) in rows, a match may span
// wrapped rows; cells, not bytes, address the result.
search :: proc(rows: []Row, pattern: string, allocator := context.allocator) -> ([]Match, Error) {
	return nil, .Not_Implemented
}

DEFAULT_HISTORY_MAX :: 1 << 20 // bytes; larger only when asked for explicitly (SS20)
DEFAULT_HISTORY_MIN :: 256 << 10 // bytes kept filled by backfill when a client names no budget

// History_Budget in bytes of encoded history rows (row_size); static when
// min == max.
History_Budget :: struct {
	min, max: u64,
}

// budget_parse reads a user setting: "<n>KB" or "<n>MB", n may have a
// fraction; 1 KB = 1024 B, 1 MB = 1024 KB.
budget_parse :: proc(text: string) -> (u64, Error) {
	unit: f64
	number := text
	switch {
	case strings.has_suffix(text, "KB"): unit, number = 1024, text[:len(text) - 2]
	case strings.has_suffix(text, "MB"): unit, number = 1024 * 1024, text[:len(text) - 2]
	case: return 0, .Bad_Budget
	}
	n, ok := strconv.parse_f64(strings.trim_space(number))
	if !ok || !(n >= 0 && n <= 1 << 30) do return 0, .Bad_Budget // NaN fails both
	return u64(n * unit + 0.5), .None
}

// row_size: what a history row costs against the budget: its text, runs and
// flags as ROWS encodes them, so core and client count the same number.
row_size :: proc(r: Row) -> u64 {
	n: u64 = 8 + 1 + 4 // line, flags, run count
	for run in r.runs do n += 2 + 2 + 2 + 4 + u64(len(run.text)) // style, link, cells, text length + bytes
	return n
}
