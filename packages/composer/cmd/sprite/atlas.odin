package sprite

// Glyph_Atlas: one texture of glyph bitmaps, packed on shelves and uploaded
// glyph by glyph.
//
// Invariants:
// - A cell is the bitmap plus ATLAS_PAD transparent texels on each side, and
//   the whole cell is uploaded. Filtering at a glyph's edge therefore reads
//   zero, also where a reset left older texels in the texture.
// - Nothing is evicted one by one. A full atlas is reset as a whole: packer and
//   glyph table are emptied, and the same insertions give the same places.
// - Zero heap allocations after _atlas_init.

import "base:runtime"
import contract "../../backend"
import tc "../../../text/core"

ATLAS_PAD          :: 1
DEFAULT_ATLAS_SIZE :: 1024
MAX_ATLAS_SIZE     :: 8192 // WebGPU's default maxTextureDimension2D (www.w3.org/TR/webgpu/#limits)
MAX_CELL_EXTENT    :: 512  // longest side of a cell: bounds the upload staging buffer
MAX_SHELVES        :: 512
DEFAULT_MAX_GLYPHS :: 4096

Atlas_Kind :: enum u8 {
	Mono,  // R8 coverage
	Color, // BGRA8 premultiplied
}

@(rodata, private)
ATLAS_FORMAT := [Atlas_Kind]contract.Gpu_Format{
	.Mono  = .R8_Unorm,
	.Color = .BGRA8_Unorm,
}

@(rodata, private)
ATLAS_TEXEL_BYTES := [Atlas_Kind]int{
	.Mono  = 1,
	.Color = 4,
}

@(private)
Shelf :: struct {
	y, height, used: int,
}

@(private)
Shelf_Packer :: struct {
	size:    int,
	next_y:  int,
	count:   int,
	shelves: [MAX_SHELVES]Shelf,
}

@(private)
_packer_reset :: proc "contextless" (p: ^Shelf_Packer, size: int) {
	p.size = size
	p.next_y = 0
	p.count = 0
}

// _packer_place finds room for a w x h cell: the lowest shelf that fits, unless
// more than half of that shelf's height would be wasted and a new shelf can
// still be opened.
@(private)
_packer_place :: proc "contextless" (p: ^Shelf_Packer, w, h: int) -> (x, y: int, ok: bool) {
	if w <= 0 || h <= 0 || w > p.size || h > p.size do return 0, 0, false

	best := -1
	for shelf, i in p.shelves[:p.count] {
		if shelf.height < h || shelf.used + w > p.size do continue
		if best < 0 || shelf.height < p.shelves[best].height do best = i
	}
	can_open := p.count < MAX_SHELVES && p.next_y + h <= p.size
	if best < 0 || (p.shelves[best].height > 2 * h && can_open) {
		if !can_open do return 0, 0, false
		best = p.count
		p.shelves[best] = {y = p.next_y, height = h}
		p.count += 1
		p.next_y += h
	}

	shelf := &p.shelves[best]
	x, y = shelf.used, shelf.y
	shelf.used += w
	return x, y, true
}

@(private)
Glyph_Key :: struct {
	face:      tc.Face,
	glyph_id:  u32,
	size_bits: u32,
	weight:    Font_Weight, // .Regular unless the weight is a font variation
	subpixel:  u8,          // quarter-pixel bin
}

@(private)
Glyph_Entry :: struct {
	x, y, w, h: u16, // the bitmap's texels, without padding; w = 0: nothing to draw
	left, top:  i32, // bearings in bitmap pixels
	scale:      f32, // bitmap pixels -> physical pixels (tc.Bitmap.scale)
}

@(private)
Atlas_Error :: enum u8 {
	None,
	Full,      // a reset makes room
	Too_Large, // a reset does not help
}

@(private)
Glyph_Atlas :: struct {
	kind:       Atlas_Kind,
	tex:        contract.Gpu_Texture,
	view:       contract.Gpu_TextureView,
	packer:     Shelf_Packer,
	glyphs:     map[Glyph_Key]Glyph_Entry,
	max_glyphs: int,
	uploads:    u64,
	resets:     u64,
}

@(private)
_atlas_init :: proc(a: ^Glyph_Atlas, kind: Atlas_Kind, device: contract.Gpu_Device, size, max_glyphs: int, allocator: runtime.Allocator) -> Sprite_Init_Error {
	a.kind = kind
	a.max_glyphs = max_glyphs
	_packer_reset(&a.packer, size)

	a.glyphs.allocator = allocator
	if reserve(&a.glyphs, max_glyphs) != nil do return .Out_Of_Memory

	a.tex = contract.create_texture(device, u32(size), u32(size), ATLAS_FORMAT[kind], .Copy_Dst | .Texture_Binding)
	if rawptr(a.tex) == nil do return .Gpu_Object_Failed
	a.view = contract.create_texture_view(a.tex)
	if rawptr(a.view) == nil do return .Gpu_Object_Failed
	return .None
}

@(private)
_atlas_destroy :: proc(a: ^Glyph_Atlas) {
	if rawptr(a.view) != nil do contract.destroy_texture_view(a.view)
	if rawptr(a.tex) != nil do contract.destroy_texture(a.tex)
	delete(a.glyphs)
	a^ = {}
}

@(private)
_atlas_reset :: proc(a: ^Glyph_Atlas) {
	clear(&a.glyphs)
	_packer_reset(&a.packer, a.packer.size)
	a.resets += 1
}

// _atlas_insert packs bmp, uploads its cell through staging, and records it
// under key. An empty bitmap takes a table entry but no texels.
@(private)
_atlas_insert :: proc(a: ^Glyph_Atlas, queue: contract.Gpu_Queue, staging: []u8, key: Glyph_Key, bmp: tc.Bitmap) -> (entry: Glyph_Entry, err: Atlas_Error) {
	empty := bmp.width <= 0 || bmp.height <= 0 || len(bmp.pixels) == 0
	cell_w := bmp.width + 2 * ATLAS_PAD
	cell_h := bmp.height + 2 * ATLAS_PAD
	if !empty && max(cell_w, cell_h) > min(MAX_CELL_EXTENT, a.packer.size) do return {}, .Too_Large
	if len(a.glyphs) >= a.max_glyphs do return {}, .Full
	if empty {
		a.glyphs[key] = {}
		return {}, .None
	}

	x, y, ok := _packer_place(&a.packer, cell_w, cell_h)
	if !ok do return {}, .Full

	texel := ATLAS_TEXEL_BYTES[a.kind]
	stride := cell_w * texel
	cell := staging[:stride * cell_h]
	runtime.mem_zero(raw_data(cell), len(cell))
	for row in 0 ..< bmp.height {
		dst := cell[(row + ATLAS_PAD) * stride + ATLAS_PAD * texel:]
		copy(dst[:bmp.width * texel], bmp.pixels[row * bmp.pitch:])
	}
	contract.write_texture_region(queue, a.tex, u32(x), u32(y), u32(cell_w), u32(cell_h), u32(stride), cell)
	a.uploads += 1

	entry = {
		x     = u16(x + ATLAS_PAD),
		y     = u16(y + ATLAS_PAD),
		w     = u16(bmp.width),
		h     = u16(bmp.height),
		left  = i32(bmp.left),
		top   = i32(bmp.top),
		scale = bmp.scale,
	}
	a.glyphs[key] = entry
	return entry, .None
}
