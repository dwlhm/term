package state_sync

// Everything in a Frame besides rows: UI hints (D7), OSC 8400 grids (D9),
// images (D10) and events (D11, D12).

import ie "../vt/input_encode"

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
	default_fg:     [3]u8, // OSC 10, when .Foreground in colors_set
	default_bg:     [3]u8, // OSC 11, when .Background in colors_set
	scroll_lines:   u8, // lines per wheel step the program asked for, 0 = client default
	input_modes:    Input_Modes,
	focused_grid:   Grid_Id, // the surface the program focused (OSC 8400), 0 = the main screen
	colors_set:     Dynamic_Color_Set, // the colours the program set; the rest are the client's own
	cursor_color:   [3]u8, // OSC 12, when .Cursor in colors_set
	reverse_video:  bool, // DECSCNM (?5): draw the screen with default fg and bg swapped
	palette:        Palette, // OSC 4 entries the program set
	progress:       Progress, // OSC 9;4
	icon_image:     u32, // OSC 8403: KGP image id for the program's icon (0 = none)
}

// Progress: what the program last reported with OSC 9;4 (ConEmu): state 0
// none, 1 normal, 2 error, 3 indeterminate, 4 paused; value 0-100.
Progress :: struct {
	state: u8,
	value: u8,
}

// Palette: the 256-colour palette entries a program set (OSC 4, reset by OSC
// 104 and RIS); an entry outside `set` is the client's own (its theme).
Palette :: struct {
	rgb: [256][3]u8,
	set: [4]u64, // bit i of set[i / 64]: entry i is set
}

// Dynamic_Color: the xterm dynamic colours a program can set (OSC 10, 11, 12)
// and reset (OSC 110, 111, 112).
Dynamic_Color     :: enum u8 { Foreground, Background, Cursor }
Dynamic_Color_Set :: bit_set[Dynamic_Color; u8]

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
	image:   u32,    // bound Kitty image (0 = surface displays its grid)
	fit:     u8,     // Surface_Fit
	flags:   Grid_Flags,
}

// Grid_Flag: what the user may do with a surface. A core that does not say allows all.
Grid_Flag  :: enum u8 { Resizable, Accept_Input }
Grid_Flags :: bit_set[Grid_Flag; u8]
GRID_FLAGS_DEFAULT :: Grid_Flags{.Resizable, .Accept_Input}

Grid_Change :: struct {
	op:   Grid_Op,
	desc: Grid_Desc, // Destroy reads only desc.id
}

// Image_Frame: one frame of an image. Its pixels travel apart from frames:
// a local client gets them as a read-only shared memory fd, any other asks
// for them by hash; rgba is filled only for in-process clients.
Image_Frame :: struct {
	delay_ms:      u32,
	x, y:          u32, // where the frame sits on the image (animation)
	width, height: u32,
	composition:   u8,  // kitty's: 0 = blend, 1 = replace
	channels:      u8,  // 3 = RGB, 4 = RGBA
	hash:          u64, // of its pixels
	size:          u32, // bytes of pixels
	rgba:          []u8, // never on the wire
}

// Image_Define is sent when an image is (re)defined, never while it plays:
// the client plays the frames itself (Q1). anim/loops/current: how it plays.
Image_Define :: struct {
	id:            u32,
	width, height: u32,
	hash:          u64, // of the whole definition
	anim:          u8,  // 0 = still, else kitty's: 1 stopped, 2 loading, 3 running
	loops:         u32, // 0 = forever
	current:       u32, // the frame shown first
	frames:        []Image_Frame,
}

Placement :: struct {
	id:            u32,
	image:         u32,
	grid:          Grid_Id,
	line:          Line,
	col:           u16,
	cols, rows:    u16,
	src:           [4]u32, // the part of the image shown: x, y, w, h (0 w/h = all)
	z:             i32,
	cell_x_offset: u16, // pixel offset inside the first cell (KGP X/Y)
	cell_y_offset: u16,
}

Title_Event     :: struct { text: string }
Notify_Event    :: struct { title, body: string }
Clipboard_Event :: struct { target: u8, data: []u8 } // OSC 52, ≤ 1 MiB
Bell_Event      :: struct {}
// Dropped_Event: how many notifications and clipboard writes the program sent
// that the terminal's full effect queue turned away (vt law V7).
Dropped_Event   :: struct { count: u32 }
// Unknown_Event: a kind this client does not know; it must be ignored (D12).
Unknown_Event   :: struct { kind: u16, body: []u8 }

Event :: union {
	Title_Event,
	Notify_Event,
	Clipboard_Event,
	Bell_Event,
	Dropped_Event,
	Unknown_Event,
}
