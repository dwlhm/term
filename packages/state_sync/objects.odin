package state_sync

// Everything in a Frame besides rows: UI hints (D7), OSC 8400 grids (D9),
// images (D10) and events (D11, D12).

import ie "../../src/core/terminal/input_encode"

// Input_Modes: what the program asked of its terminal. A VT adapter copies
// them to its host terminal, so bytes typed there need no re-encoding.
Input_Modes :: struct {
	key:             ie.Key_Modes,
	mouse:           ie.Mouse_Modes,
	bracketed_paste: bool, // ?2004
	report_focus:    bool, // ?1004
}

Ui_Hints :: struct {
	mouse_captured: bool, // clicks go to the program, not to selection
	alt_screen:     bool, // a wheel without mouse capture becomes arrow keys
	sync_output:    bool, // ?2026 held: keep showing the previous frame
	pointer:        string, // OSC 22 pointer shape name, "" = default
	default_fg:     [3]u8,
	default_bg:     [3]u8,
	scroll_lines:   u8, // lines per wheel step the program asked for, 0 = client default
	input_modes:    Input_Modes,
	focused_grid:   Grid_Id, // the surface the program focused (OSC 8400), 0 = the main screen
}

Grid_Kind :: enum u8 { Split, Popup }
Grid_Op   :: enum u8 { Create, Update, Destroy }

Grid_Desc :: struct {
	id:      Grid_Id,
	kind:    Grid_Kind,
	parent:  Grid_Id,
	dir:     u8,     // split direction as OSC 8400 defines it
	ratio:   u8,     // split percent
	z:       i32,
	anchor:  u8,
	rect:    [4]i32, // popup: requested col, row (may be negative: cursor-relative); width, height in cells
	chrome:  u8,
	visible: bool,
	title:   string,
}

Grid_Change :: struct {
	op:   Grid_Op,
	desc: Grid_Desc, // Destroy reads only desc.id
}

Image_Frame :: struct {
	delay_ms: u32,
	rgba:     []u8,
}

// Image_Define is sent once per id; the client plays the frames itself (Q1).
Image_Define :: struct {
	id:            u32,
	width, height: u32,
	hash:          u64,
	frames:        []Image_Frame,
}

Placement :: struct {
	id:         u32,
	image:      u32,
	grid:       Grid_Id,
	line:       Line,
	col:        u16,
	cols, rows: u16,
	z:          i32,
}

Title_Event     :: struct { text: string }
Notify_Event    :: struct { title, body: string }
Clipboard_Event :: struct { target: u8, data: []u8 } // OSC 52, ≤ 1 MiB
Bell_Event      :: struct {}
// Unknown_Event: a kind this client does not know; it must be ignored (D12).
Unknown_Event   :: struct { kind: u16, body: []u8 }

Event :: union {
	Title_Event,
	Notify_Event,
	Clipboard_Event,
	Bell_Event,
	Unknown_Event,
}
