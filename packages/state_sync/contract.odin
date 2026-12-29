package state_sync

// Capabilities and versions (D13, D17), semantic input (D7) and the errors every operation of the model returns.

import ie "../vt/input_encode"

Error :: enum u8 {
	None,
	Not_Implemented,
	Unknown_Seq,   // an ack for a frame that was never sent
	Stale_Frame,   // base_seq is not the state the mirror holds
	Bad_Range,     // a history range outside the grid, or a frame line no core makes (negative, or past top + rows)
	Unsupported,   // the program did not ask for this input
	Bad_Budget,    // a budget text that is not "<n>KB" or "<n>MB"
	Bad_Input,     // raw input that is not UTF-8 outside escape sequences, or over INPUT_MAX_BYTES (SS26)
	Too_Big,       // a frame describing more grids or surface cells than a core makes
}

// MIRROR_MAX_GRIDS / MIRROR_SURFACE_CELLS: the most a core describes, so the
// most a mirror holds: the main grid plus terminal.MAX_SURFACES surfaces whose
// rows × cols fit terminal.MAX_SURFACE_CELL_BUDGET together (a test keeps them
// equal). The main grid's rows are a u16 already.
MIRROR_MAX_GRIDS     :: 1 + 256
MIRROR_SURFACE_CELLS :: 1_048_576

// INPUT_MAX_BYTES: the most one input (raw bytes, a paste) may carry.
INPUT_MAX_BYTES :: 1 << 20

// Image_Shm: image pixels may come as read-only shared memory fds (a local
// client whose IPC connection takes fds); otherwise it asks for IMAGE_DATA.
Cap :: enum u8 { State_Sync, Semantic_Input, Images, Surfaces, History, Raw_Stream, Image_Shm }
Caps :: bit_set[Cap; u64] // ATTACH carries want_caps; the core answers with want & offered

Model_Version :: struct { major, minor, patch: u8 }

MODEL_VERSION :: Model_Version{0, 3, 0}

// model_pack / model_unpack: the version as a u32 (major << 16 | minor << 8 | patch), as on the wire.
model_pack :: proc(v: Model_Version) -> u32 { return u32(v.major) << 16 | u32(v.minor) << 8 | u32(v.patch) }
model_unpack :: proc(n: u32) -> Model_Version { return {u8(n >> 16), u8(n >> 8), u8(n)} }

// model_compatible: before 1.0 major and minor must match (unstable); from 1.0
// on a minor only adds kinds and tail fields, so the major decides.
model_compatible :: proc(a, b: Model_Version) -> bool {
	if a.major != b.major do return false
	return a.major > 0 || a.minor == b.minor
}

Wheel_Input  :: struct { steps: i16, col, row, px, py: int, mods: ie.Mods } // steps > 0 = up
Paste_Input  :: struct { text: string }
Focus_Input  :: struct { focused: bool }
Resize_Input :: struct { cols, rows, xpixel, ypixel: u16 }
Raw_Input    :: struct { bytes: []u8 } // agents and VT adapters; sanitized by the core (D7)

// Surface_Input: the viewer acting on an OSC 8400 surface (D9). The core
// applies it to its own surface and tells the program (OSC 8400;9/6/8).
Surface_Op    :: enum u8 { Resize, Close, Focus }
Surface_Input :: struct {
	op:        Surface_Op,
	id:        Grid_Id,
	cols:      u16,
	rows:      u16,
	width_px:  u32,
	height_px: u32,
	scale_pct: u16, // 100 = 1x, 200 = 2x, 0 = unknown
}

// Clear_History_Input asks the core to erase saved scrollback lines on the
// target grid so scroll-up / history requests never resurrect cleared lines.
Clear_History_Input :: struct {}

// Input: what a client sends; the core encodes it for the program's modes.
Input :: union {
	ie.Key_Event,
	ie.Mouse_Event,
	Wheel_Input,
	Paste_Input,
	Focus_Input,
	Resize_Input,
	Raw_Input,
	Surface_Input,
	Clear_History_Input,
}
