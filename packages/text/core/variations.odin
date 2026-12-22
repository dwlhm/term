package text_core

// Font variations (TC6).
//
// A Style's variations are (axis tag, design-space value) pairs for style.face.
// Every tag must be an axis of style.face (else Error.Invalid_Argument), each
// tag at most once, each value finite. A value outside the axis range is
// clamped to it, as the OpenType Font Variations Overview says for the user
// (design) scale (learn.microsoft.com/en-us/typography/opentype/spec/
// otvaroverview, 2024-05-30, "Coordinate Scales and Normalization"): "Force
// the user-scale coordinate value to be in range by clamping to the minimum and
// maximum values".
//
// Base coordinates: a face loaded as a named instance (face_index bits 16-30,
// freetype VER-2-14-3 include/freetype/freetype.h:2637-2649, as
// fallback_darwin.odin loads them) starts at that instance's coordinates, read
// with FT_Get_Var_Design_Coordinates after FT_New_Face. Empty variations mean
// those coordinates, and a variation replaces one axis of them; for other faces
// they are the 'fvar' defaults.
//
// Fallback faces: a face of the style face's fallback chain takes the
// variations whose tags are axes of that face and ignores the rest; a face
// without axes is drawn at its default.
//
// Shaping sets the coordinates with hb_font_set_variations (harfbuzz 14.5.1
// src/hb-font.h:1242), raster with FT_Set_Var_Design_Coordinates (freetype
// VER-2-14-3 include/freetype/ftmm.h:499-501), both from the same clamped
// values; FreeType gets them as 16.16 converted by the spec's rule
// (otvaroverview, same section): "Multiply the fractional component by 65536,
// and round the result to the nearest integer (for fractional values of 0.5
// and higher, take the next higher integer; for other fractional values,
// truncate)."
//
// Each distinct (face, coordinates) gets a small instance id, which the glyph
// cache key holds, so glyphs of different instances never share an entry. The
// ids live in a fixed table of Config.max_var_instances; when it is full, the
// least recently used id is recycled and its glyphs are dropped from the cache.

import "core:c"
import "core:math"
import "ffi"

// Tag is an OpenType tag, e.g. Tag{'w', 'g', 'h', 't'}.
Tag :: distinct [4]u8

// Variation sets one axis, in the axis's design-space (user) scale, e.g.
// {Tag{'w','g','h','t'}, 650}.
Variation :: struct {
	tag:   Tag,
	value: f32,
}

// Axis is one axis of a variable face, in 'fvar' order.
Axis :: struct {
	tag:     Tag,
	min:     f32,
	default: f32,
	max:     f32,
	hidden:  bool, // 'fvar' HIDDEN_AXIS flag: not meant to be shown in a UI
}

// Instance is a named instance of a variable face: its subfamily name ("" when
// the 'name' table has none in English) and one design value per axis, in
// axis order.
Instance :: struct {
	name:   string,
	coords: []f32,
}

// Var_Id names a (face, coordinates) instance; 0 is a face's default.
@(private)
Var_Id :: u32
@(private)
VAR_ID_NONE :: max(Var_Id) // no coordinates applied yet

@(private)
Var_Coord :: struct {
	axis:  int, // index into the face's axes
	value: f32, // clamped design value, != the face's base coordinate
}

@(private)
Var_Instance :: struct {
	face:      Face, // 0 = free slot
	count:     int,  // coords used in Library.var_coords[slot * max_variations:]
	last_used: u64,
}

@(private = "file")
_tag_to_hb :: proc "contextless" (t: Tag) -> ffi.hb_tag_t {
	return ffi.hb_tag_t(t[0]) << 24 | ffi.hb_tag_t(t[1]) << 16 | ffi.hb_tag_t(t[2]) << 8 | ffi.hb_tag_t(t[3])
}

@(private = "file")
_tag_from_hb :: proc "contextless" (t: ffi.hb_tag_t) -> Tag {
	return Tag{u8(t >> 24), u8(t >> 16), u8(t >> 8), u8(t)}
}

// _load_variations reads the face's axes and named instances into entry,
// allocated with lib.allocator (freed by _free_variations).
@(private)
_load_variations :: proc(lib: ^Library, entry: ^Face_Entry) -> Error {
	if entry.ft_face.face_flags & ffi.FT_FACE_FLAG_SFNT == 0 do return .None
	face := ffi.hb_font_get_face(entry.hb_font)
	n := int(ffi.hb_ot_var_get_axis_count(face))
	if n == 0 do return .None

	infos, e1 := make([]ffi.hb_ot_var_axis_info_t, n, lib.allocator)
	if e1 != nil do return .Init_Failed
	defer delete(infos, lib.allocator)
	got := c.uint(n)
	ffi.hb_ot_var_get_axis_infos(face, 0, &got, raw_data(infos))
	if int(got) != n do return .Invalid_Font

	axes, e2 := make([]Axis, n, lib.allocator)
	if e2 != nil do return .Init_Failed
	entry.axes = axes
	for info, i in infos {
		axes[i] = Axis{
			tag     = _tag_from_hb(info.tag),
			min     = info.min_value,
			default = info.default_value,
			max     = info.max_value,
			hidden  = info.flags & ffi.HB_OT_VAR_AXIS_FLAG_HIDDEN != 0,
		}
	}
	hb_vars, e3 := make([]ffi.hb_variation_t, n, lib.allocator)
	if e3 != nil do return .Init_Failed
	entry.hb_vars = hb_vars
	ft_coords, e4 := make([]ffi.FT_Fixed, n, lib.allocator)
	if e4 != nil do return .Init_Failed
	entry.ft_coords = ft_coords
	base, e8 := make([]f32, n, lib.allocator)
	if e8 != nil do return .Init_Failed
	entry.base_coords = base
	if ffi.FT_Get_Var_Design_Coordinates(entry.ft_face, ffi.FT_UInt(n), raw_data(ft_coords)) != 0 do return .Invalid_Font
	for v, i in ft_coords do base[i] = f32(f64(v) / 65536)

	count := int(ffi.hb_ot_var_get_named_instance_count(face))
	if count == 0 do return .None
	names, e5 := make([]string, count, lib.allocator)
	if e5 != nil do return .Init_Failed
	entry.instance_names = names
	coords, e6 := make([]f32, count * n, lib.allocator)
	if e6 != nil do return .Init_Failed
	entry.instance_coords = coords
	for i in 0 ..< count {
		got_coords := c.uint(n)
		ffi.hb_ot_var_named_instance_get_design_coords(face, c.uint(i), &got_coords, raw_data(coords[i * n:]))
		if int(got_coords) != n do return .Invalid_Font

		name_id := ffi.hb_ot_var_named_instance_get_subfamily_name_id(face, c.uint(i))
		size: c.uint = 0
		full := ffi.hb_ot_name_get_utf8(face, name_id, nil, &size, nil)
		if full == 0 do continue
		buf, e7 := make([]u8, int(full) + 1, lib.allocator)
		if e7 != nil do return .Init_Failed
		size = c.uint(len(buf))
		ffi.hb_ot_name_get_utf8(face, name_id, nil, &size, raw_data(buf))
		names[i] = string(buf[:size])
	}
	return .None
}

@(private)
_free_variations :: proc(lib: ^Library, entry: ^Face_Entry) {
	for name in entry.instance_names {
		if len(name) > 0 do delete(name, lib.allocator)
	}
	delete(entry.instance_names, lib.allocator)
	delete(entry.instance_coords, lib.allocator)
	delete(entry.ft_coords, lib.allocator)
	delete(entry.base_coords, lib.allocator)
	delete(entry.hb_vars, lib.allocator)
	delete(entry.axes, lib.allocator)
	entry.instance_names = nil
	entry.instance_coords = nil
	entry.ft_coords = nil
	entry.base_coords = nil
	entry.hb_vars = nil
	entry.axes = nil
}

// face_axes copies face's variation axes, in 'fvar' order, into out and
// returns how many there are (0 for a face that is not variable). out shorter
// than that: Error.Capacity with the count, nothing written.
@(require_results)
face_axes :: proc(lib: ^Library, face: Face, out: []Axis) -> (int, Error) {
	if lib == nil || lib.ft_lib == nil || !_face_valid(lib, face) do return 0, .Invalid_Argument
	axes := lib.faces[int(face) - 1].axes
	if len(out) < len(axes) do return len(axes), .Capacity
	copy(out, axes)
	return len(axes), .None
}

// face_instances writes face's named instances into out, their coordinates
// into coord_buf (len(axes) values each, in axis order), and returns how many
// there are. Instance.name points into lib and stays valid until
// library_destroy. out or coord_buf too short: Error.Capacity with the count,
// nothing written.
@(require_results)
face_instances :: proc(lib: ^Library, face: Face, out: []Instance, coord_buf: []f32) -> (int, Error) {
	if lib == nil || lib.ft_lib == nil || !_face_valid(lib, face) do return 0, .Invalid_Argument
	entry := &lib.faces[int(face) - 1]
	n := len(entry.instance_names)
	if len(out) < n || len(coord_buf) < len(entry.instance_coords) do return n, .Capacity
	copy(coord_buf, entry.instance_coords)
	axes := len(entry.axes)
	for i in 0 ..< n {
		out[i] = Instance{name = entry.instance_names[i], coords = coord_buf[i * axes:(i + 1) * axes]}
	}
	return n, .None
}

// _check_variations validates style.variations against style.face (rules at
// the top of this file).
@(private)
_check_variations :: proc(lib: ^Library, style: Style) -> Error {
	if len(style.variations) == 0 do return .None
	if len(style.variations) > lib.max_variations do return .Capacity
	axes := lib.faces[int(style.face) - 1].axes
	for v, i in style.variations {
		if math.is_nan(v.value) || math.is_inf(v.value) do return .Invalid_Argument
		found := false
		for a in axes {
			if a.tag == v.tag {
				found = true
				break
			}
		}
		if !found do return .Invalid_Argument
		for w in style.variations[:i] {
			if w.tag == v.tag do return .Invalid_Argument
		}
	}
	return .None
}

// _var_instance returns the instance id of face at the (already checked)
// variations: 0 when none of them moves one of face's axes off its base
// coordinate.
@(private)
_var_instance :: proc(lib: ^Library, face: Face, variations: []Variation) -> Var_Id {
	if len(variations) == 0 do return 0
	entry := &lib.faces[int(face) - 1]
	if len(entry.axes) == 0 do return 0

	// The coordinates that differ from the base, sorted by axis.
	want := lib.var_scratch[:0]
	for v in variations {
		for a, ai in entry.axes {
			if a.tag != v.tag do continue
			value := clamp(v.value, a.min, a.max)
			if value != entry.base_coords[ai] {
				want = lib.var_scratch[:len(want) + 1]
				want[len(want) - 1] = Var_Coord{ai, value}
			}
			break
		}
	}
	if len(want) == 0 do return 0
	for i in 1 ..< len(want) {
		cur := want[i]
		j := i - 1
		for j >= 0 && want[j].axis > cur.axis {
			want[j + 1] = want[j]
			j -= 1
		}
		want[j + 1] = cur
	}

	lib.var_clock += 1
	free_slot, lru_slot := -1, -1
	for &inst, slot in lib.var_instances {
		if inst.face == 0 {
			if free_slot < 0 do free_slot = slot
			continue
		}
		if lru_slot < 0 || inst.last_used < lib.var_instances[lru_slot].last_used do lru_slot = slot
		if inst.face != face || inst.count != len(want) do continue
		have := lib.var_coords[slot * lib.max_variations:][:inst.count]
		same := true
		for k in 0 ..< len(want) {
			if have[k] != want[k] {
				same = false
				break
			}
		}
		if same {
			inst.last_used = lib.var_clock
			return Var_Id(slot + 1)
		}
	}

	slot := free_slot
	if slot < 0 {
		slot = lru_slot
		_var_instance_recycle(lib, Var_Id(slot + 1))
	}
	copy(lib.var_coords[slot * lib.max_variations:][:len(want)], want)
	lib.var_instances[slot] = Var_Instance{face = face, count = len(want), last_used = lib.var_clock}
	return Var_Id(slot + 1)
}

// _var_instance_recycle frees id: its glyphs leave the cache, and a face that
// has its coordinates applied sets them again on next use.
@(private = "file")
_var_instance_recycle :: proc(lib: ^Library, id: Var_Id) {
	_glyph_cache_drop_instance(&lib.glyph_cache, id)
	for i in 0 ..< lib.face_count {
		if lib.faces[i].applied == id do lib.faces[i].applied = VAR_ID_NONE
	}
	lib.var_instances[int(id) - 1] = {}
}

// _apply_coords sets entry's design coordinates for instance id on the
// FreeType face and the HarfBuzz font (see the top of this file). Size is set
// by the caller after this.
@(private)
_apply_coords :: proc(lib: ^Library, entry: ^Face_Entry, id: Var_Id) -> Error {
	for a, i in entry.axes {
		entry.hb_vars[i] = ffi.hb_variation_t{_tag_to_hb(a.tag), entry.base_coords[i]}
	}
	if id != 0 {
		inst := lib.var_instances[int(id) - 1]
		for vc in lib.var_coords[int(id - 1) * lib.max_variations:][:inst.count] {
			entry.hb_vars[vc.axis].value = vc.value
		}
	}
	for v, i in entry.hb_vars {
		entry.ft_coords[i] = ffi.FT_Fixed(math.floor(f64(v.value) * 65536 + 0.5))
	}
	if ffi.FT_Set_Var_Design_Coordinates(entry.ft_face, ffi.FT_UInt(len(entry.ft_coords)), raw_data(entry.ft_coords)) != 0 {
		return .Invalid_Font
	}
	return .None
}

// _apply_hb_coords hands the same coordinates to HarfBuzz after
// hb_ft_font_changed (which copies FreeType's normalized coordinates into the
// hb_font): hb_font_set_variations normalizes them itself (with 'avar'), and
// hb_ft_hb_font_changed makes hb-ft push its state to the FT_Face now
// (harfbuzz 14.5.1 src/hb-ft.cc:164-248: FT_Set_Char_Size from the font scale
// and FT_Set_Var_Design_Coordinates from `coords[i] * 65536.f`), so the
// spec-rounded FreeType coordinates are set again last.
@(private)
_apply_hb_coords :: proc(entry: ^Face_Entry) -> Error {
	ffi.hb_font_set_variations(entry.hb_font, raw_data(entry.hb_vars), c.uint(len(entry.hb_vars)))
	ffi.hb_ft_hb_font_changed(entry.hb_font)
	if ffi.FT_Set_Var_Design_Coordinates(entry.ft_face, ffi.FT_UInt(len(entry.ft_coords)), raw_data(entry.ft_coords)) != 0 {
		return .Invalid_Font
	}
	return .None
}
