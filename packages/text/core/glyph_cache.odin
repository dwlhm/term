package text_core

// Fixed-capacity LRU glyph bitmap cache with a single pre-allocated pixel
// arena. Performs zero Odin heap allocations after library_init.
//
// Eviction policy: exact Least-Recently-Used (LRU) via an intrusive
// doubly-linked list. When the entry table reaches capacity, the LRU entry is
// evicted. When the pixel arena cannot satisfy a new bitmap at its bump cursor,
// LRU entries are evicted as needed and live bitmaps are compacted toward
// offset 0 in-place. If a single bitmap exceeds the total pixel arena capacity,
// glyph_raster returns Error.Capacity without evicting existing entries.

import "base:runtime"
import "core:mem"

@(private = "file")
HASH_EMPTY :: i32(-1)
@(private = "file")
HASH_TOMBSTONE :: i32(-2)

Glyph_Cache_Stats :: struct {
	hits:           u64,
	misses:         u64,
	evictions:      u64,
	count:          int,
	capacity:       int,
	bytes_used:     int,
	bytes_capacity: int,
}

@(private = "package")
Glyph_Cache_Key :: struct {
	face:      Face,
	glyph_id:  u32,
	size_bits: u32,
	instance:  Var_Id, // (var_instance_id << 2) | subpixel_x_bin (0..3)
}

@(private = "package")
Glyph_Cache_Entry :: struct {
	key:          Glyph_Cache_Key,
	occupied:     bool,
	prev:         i32,
	next:         i32,
	pixel_offset: int,
	pixel_len:    int,
	width:        int,
	height:       int,
	pitch:        int,
	left:         int,
	top:          int,
	format:       Pixel_Format,
	scale:        f32,
}

@(private = "package")
Glyph_Cache :: struct {
	entries:       []Glyph_Cache_Entry,
	hash_slots:    []i32,
	compact_order: []i32,
	pixel_buf:     []u8,
	pixel_used:    int,
	live_bytes:    int,
	lru_head:      i32,
	lru_tail:      i32,
	free_head:     i32,
	count:         int,
	tombstones:    int,
	hits:          u64,
	misses:        u64,
	evictions:     u64,
	allocator:     runtime.Allocator,
}

@(private = "file")
_next_pow2 :: proc "contextless" (v: int) -> int {
	p := 8
	for p < v {
		p <<= 1
	}
	return p
}

@(private = "file")
_hash_key :: #force_inline proc "contextless" (k: Glyph_Cache_Key) -> u64 {
	// The four 32-bit fields packed into two words, mixed with the splitmix64
	// finalizer (multiply, xor-shift), so the low bits the table masks with
	// depend on every field: two dependent multiplies instead of one per byte.
	a := u64(k.face) << 32 | u64(k.glyph_id)
	b := u64(k.size_bits) << 32 | u64(k.instance)
	h := (a ~ (b << 23 | b >> 41)) * 0x9E3779B97F4A7C15
	h ~= h >> 31
	h *= 0xBF58476D1CE4E5B9
	h ~= h >> 32
	return h
}

@(private = "package")
_glyph_cache_init :: proc(
	c: ^Glyph_Cache,
	max_entries: int,
	max_bytes: int,
	allocator: runtime.Allocator,
) -> Error {
	if c == nil || max_entries <= 0 || max_bytes <= 0 {
		return .Invalid_Argument
	}

	c^ = Glyph_Cache{
		lru_head  = -1,
		lru_tail  = -1,
		free_head = -1,
		allocator = allocator,
	}

	entries, e1 := make([]Glyph_Cache_Entry, max_entries, allocator)
	if e1 != nil {
		return .Init_Failed
	}
	hash_len := _next_pow2(max_entries * 2)
	hash_slots, e2 := make([]i32, hash_len, allocator)
	if e2 != nil {
		delete(entries, allocator)
		return .Init_Failed
	}
	compact_order, e3 := make([]i32, max_entries, allocator)
	if e3 != nil {
		delete(hash_slots, allocator)
		delete(entries, allocator)
		return .Init_Failed
	}
	pixel_buf, e4 := make([]u8, max_bytes, allocator)
	if e4 != nil {
		delete(compact_order, allocator)
		delete(hash_slots, allocator)
		delete(entries, allocator)
		return .Init_Failed
	}

	for i in 0 ..< hash_len {
		hash_slots[i] = HASH_EMPTY
	}
	for i in 0 ..< max_entries {
		entries[i].prev = -1
		entries[i].next = i32(i + 1) if i + 1 < max_entries else -1
	}

	c.entries = entries
	c.hash_slots = hash_slots
	c.compact_order = compact_order
	c.pixel_buf = pixel_buf
	c.free_head = 0
	return .None
}

@(private = "package")
_glyph_cache_destroy :: proc(c: ^Glyph_Cache) {
	if c == nil do return
	if c.pixel_buf != nil {
		delete(c.pixel_buf, c.allocator)
		c.pixel_buf = nil
	}
	if c.compact_order != nil {
		delete(c.compact_order, c.allocator)
		c.compact_order = nil
	}
	if c.hash_slots != nil {
		delete(c.hash_slots, c.allocator)
		c.hash_slots = nil
	}
	if c.entries != nil {
		delete(c.entries, c.allocator)
		c.entries = nil
	}
	c^ = {}
}

@(private = "file")
_lru_unlink :: proc(c: ^Glyph_Cache, idx: i32) {
	e := &c.entries[idx]
	if e.prev >= 0 {
		c.entries[e.prev].next = e.next
	} else {
		c.lru_head = e.next
	}
	if e.next >= 0 {
		c.entries[e.next].prev = e.prev
	} else {
		c.lru_tail = e.prev
	}
	e.prev = -1
	e.next = -1
}

@(private = "file")
_lru_push_front :: proc(c: ^Glyph_Cache, idx: i32) {
	e := &c.entries[idx]
	e.prev = -1
	e.next = c.lru_head
	if c.lru_head >= 0 {
		c.entries[c.lru_head].prev = idx
	} else {
		c.lru_tail = idx
	}
	c.lru_head = idx
}

@(private = "file")
_hash_find_slot :: proc(c: ^Glyph_Cache, key: Glyph_Cache_Key) -> (slot: int, entry_idx: i32, found: bool) {
	mask := u64(len(c.hash_slots) - 1)
	pos := int(_hash_key(key) & mask)
	for _ in 0 ..< len(c.hash_slots) {
		val := c.hash_slots[pos]
		if val == HASH_EMPTY {
			return pos, -1, false
		}
		if val >= 0 && c.entries[val].key == key {
			return pos, val, true
		}
		pos = (pos + 1) & int(mask)
	}
	return -1, -1, false
}

@(private = "file")
_hash_insert :: proc(c: ^Glyph_Cache, key: Glyph_Cache_Key, entry_idx: i32) {
	mask := u64(len(c.hash_slots) - 1)
	pos := int(_hash_key(key) & mask)
	for _ in 0 ..< len(c.hash_slots) {
		val := c.hash_slots[pos]
		if val == HASH_EMPTY || val == HASH_TOMBSTONE {
			if val == HASH_TOMBSTONE {
				c.tombstones -= 1
			}
			c.hash_slots[pos] = entry_idx
			return
		}
		pos = (pos + 1) & int(mask)
	}
}

@(private = "file")
_hash_rehash_in_place :: proc(c: ^Glyph_Cache) {
	for i in 0 ..< len(c.hash_slots) {
		c.hash_slots[i] = HASH_EMPTY
	}
	c.tombstones = 0
	for i in 0 ..< len(c.entries) {
		if c.entries[i].occupied {
			_hash_insert(c, c.entries[i].key, i32(i))
		}
	}
}

@(private = "file")
_glyph_cache_evict_lru :: proc(c: ^Glyph_Cache) {
	if c.lru_tail < 0 do return
	_glyph_cache_evict(c, c.lru_tail)
}

// _glyph_cache_drop_instance evicts every entry of variation instance id
// across all subpixel x bins.
@(private = "package")
_glyph_cache_drop_instance :: proc(c: ^Glyph_Cache, id: Var_Id) {
	for i in 0 ..< len(c.entries) {
		if c.entries[i].occupied && (c.entries[i].key.instance >> 2) == id {
			_glyph_cache_evict(c, i32(i))
		}
	}
}

@(private = "file")
_glyph_cache_evict :: proc(c: ^Glyph_Cache, idx: i32) {
	e := &c.entries[idx]

	if slot, _, found := _hash_find_slot(c, e.key); found {
		c.hash_slots[slot] = HASH_TOMBSTONE
		c.tombstones += 1
	}

	_lru_unlink(c, idx)
	c.live_bytes -= e.pixel_len
	e.occupied = false
	e.pixel_offset = 0
	e.pixel_len = 0

	// Return slot to free list.
	e.next = c.free_head
	c.free_head = idx
	c.count -= 1
	c.evictions += 1

	// Keep probe lengths bounded with zero allocations.
	if c.tombstones * 4 >= len(c.hash_slots) {
		_hash_rehash_in_place(c)
	}
}

@(private = "file")
_glyph_cache_compact :: proc(c: ^Glyph_Cache) {
	n := 0
	for i in 0 ..< len(c.entries) {
		if c.entries[i].occupied && c.entries[i].pixel_len > 0 {
			c.compact_order[n] = i32(i)
			n += 1
		}
	}

	// Insertion sort by pixel_offset ascending so mem.copy always shifts left.
	for i in 1 ..< n {
		cur := c.compact_order[i]
		cur_off := c.entries[cur].pixel_offset
		j := i - 1
		for j >= 0 && c.entries[c.compact_order[j]].pixel_offset > cur_off {
			c.compact_order[j + 1] = c.compact_order[j]
			j -= 1
		}
		c.compact_order[j + 1] = cur
	}

	write_off := 0
	for i in 0 ..< n {
		e := &c.entries[c.compact_order[i]]
		if e.pixel_offset != write_off {
			mem.copy(&c.pixel_buf[write_off], &c.pixel_buf[e.pixel_offset], e.pixel_len)
			e.pixel_offset = write_off
		}
		write_off += e.pixel_len
	}
	c.pixel_used = write_off
}

@(private = "package")
_glyph_cache_get :: proc(c: ^Glyph_Cache, key: Glyph_Cache_Key) -> (bmp: Bitmap, hit: bool) {
	if len(c.entries) == 0 do return {}, false
	_, idx, found := _hash_find_slot(c, key)
	if !found do return {}, false

	if idx != c.lru_head {
		_lru_unlink(c, idx)
		_lru_push_front(c, idx)
	}
	c.hits += 1

	e := &c.entries[idx]
	pixels: []u8 = nil
	if e.pixel_len > 0 {
		pixels = c.pixel_buf[e.pixel_offset : e.pixel_offset + e.pixel_len]
	}
	return Bitmap{
		pixels = pixels,
		width  = e.width,
		height = e.height,
		pitch  = e.pitch,
		left   = e.left,
		top    = e.top,
		format = e.format,
		scale  = e.scale,
	}, true
}

@(private = "package")
_glyph_cache_reserve :: proc(
	c: ^Glyph_Cache,
	need_bytes: int,
) -> (entry_idx: i32, pixel_offset: int, dst: []u8, err: Error) {
	if len(c.entries) == 0 || need_bytes > len(c.pixel_buf) {
		return -1, 0, nil, .Capacity
	}

	if c.count == len(c.entries) {
		_glyph_cache_evict_lru(c)
	}

	if need_bytes > 0 && c.pixel_used + need_bytes > len(c.pixel_buf) {
		for c.live_bytes + need_bytes > len(c.pixel_buf) && c.count > 0 {
			_glyph_cache_evict_lru(c)
		}
		_glyph_cache_compact(c)
	}

	idx := c.free_head
	if idx < 0 {
		return -1, 0, nil, .Capacity
	}
	c.free_head = c.entries[idx].next
	c.entries[idx].next = -1

	off := c.pixel_used
	c.pixel_used += need_bytes
	if need_bytes > 0 {
		dst = c.pixel_buf[off : off + need_bytes]
	}
	return idx, off, dst, .None
}

@(private = "package")
_glyph_cache_commit :: proc(
	c: ^Glyph_Cache,
	idx: i32,
	key: Glyph_Cache_Key,
	pixel_offset: int,
	pixel_len: int,
	width, height, pitch, left, top: int,
	format: Pixel_Format,
	scale: f32,
) -> Bitmap {
	e := &c.entries[idx]
	e^ = Glyph_Cache_Entry{
		key          = key,
		occupied     = true,
		prev         = -1,
		next         = -1,
		pixel_offset = pixel_offset,
		pixel_len    = pixel_len,
		width        = width,
		height       = height,
		pitch        = pitch,
		left         = left,
		top          = top,
		format       = format,
		scale        = scale,
	}

	_hash_insert(c, key, idx)
	_lru_push_front(c, idx)
	c.count += 1
	c.live_bytes += pixel_len

	pixels: []u8 = nil
	if pixel_len > 0 {
		pixels = c.pixel_buf[pixel_offset : pixel_offset + pixel_len]
	}
	return Bitmap{
		pixels = pixels,
		width  = width,
		height = height,
		pitch  = pitch,
		left   = left,
		top    = top,
		format = format,
		scale  = scale,
	}
}
