package state_sync

// The state model a session core sends its clients (spec: Term State Sync v1).
// A Frame takes a client from the state it acknowledged (base_seq) to the
// core's current state. Nothing here knows a transport or an encoding; the
// core builds frames with state_sync/build, a client applies them to a
// Screen_Mirror. Strings and slices in a Frame live in the allocator the frame
// was built with.

import cell "../vt/cell"
import parser "../vt/parser"

Grid_Id :: distinct u16 // 0 = the session's main screen; each OSC 8400 surface has its own

// ROOT_GRID: the session's main screen.
ROOT_GRID :: Grid_Id(0)
Line    :: i64          // stable row address (scrolled + row); history is above top_line
Seq     :: u64
Epoch   :: u32

Row_Flag  :: enum u8 { Wrap, Prompt }
Row_Flags :: bit_set[Row_Flag; u8]

// Run: cells with one style and link; a wide character counts 2 cells, a
// grapheme cluster travels as its UTF-8 text.
Run :: struct {
	style: u16, // id from a Style_Define of this attach
	link:  u16, // id from a Link_Define, 0 = none
	cells: u16,
	text:  string,
}

// Row: one line up to its last cell with content or attributes (trailing
// blanks are not sent). gen grows with every change of the row's content.
Row :: struct {
	line:  Line,
	gen:   u64,
	flags: Row_Flags,
	runs:  []Run,
}

Color_Kind :: enum u8 { Default, Palette, Rgb }

Color :: struct {
	kind:  Color_Kind,
	index: u8,
	rgb:   [3]u8,
}

Style :: struct {
	fg, bg:          Color,
	underline_color: Color,
	underline:       cell.Underline_Style,
	flags:           cell.Style_Flags,
	overline:        bool, // SGR 53
}

Style_Define :: struct {
	id:    u16,
	style: Style,
}

Link_Define :: struct {
	id:  u16,
	uri: string, // sanitized by the core: allowed scheme, no control characters
}

Cursor :: struct {
	grid:     Grid_Id,
	row, col: u16,
	shape:    parser.Cursor_Shape,
	blink:    bool,
	visible:  bool,
}

// Grid_View: where one grid stands in this frame and which of its rows changed.
Grid_View :: struct {
	grid:          Grid_Id,
	top_line:      Line,
	history_count: i64,
	rows, cols:    u16,
	changed:       []Row,
}

Frame :: struct {
	seq:      Seq,
	base_seq: Seq,   // the acknowledged state this frame starts from (0 = nothing)
	epoch:    Epoch, // a new epoch replaces every visible row (D2: resize, alt screen, ED 3, restore)
	views:    []Grid_View,
	styles:   []Style_Define, // only ids this attach has not seen yet
	links:    []Link_Define,
	cursor:   Cursor,
	hints:    Maybe(Ui_Hints), // nil = unchanged
	grids:    []Grid_Change,
	images:   []Image_Define,
	places:   []Placement,
	unplaces: []u32,
	undefines: []u32, // images gone: their placements went first
	events:   []Event,
}
