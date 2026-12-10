package terminal_egc

import "base:runtime"

// MAX_EGC_ENTRIES: clusters held at once. A full pool asks its owner which
// entries cells still use (on_full) and frees the rest; indices that stay
// never move, so no cell changes.
MAX_EGC_ENTRIES :: 1 << 16
MAX_EGC_RUNES   :: 8

// EGC_INDEX_BASE offsets a pool index when stored in a cell's `char` field, so
// index 0 never collides with the empty-cell sentinel (char == 0 / ' '). A cell
// with Has_Egc set stores (EGC_INDEX_BASE + index) in `char`.
EGC_INDEX_BASE :: rune(0x110000)

// _SWEEP_EVERY: new clusters asked for between two sweeps, so a stream of
// ever new clusters into a pool cells keep full costs O(1) each, not a sweep.
@(private)
_SWEEP_EVERY :: MAX_EGC_ENTRIES / 8

@(private)
_PAGE :: 1024 // entries per page: pages never move, so egc_pool_get's runes stay put

Egc_Key :: struct {
	runes: [MAX_EGC_RUNES]rune,
	len:   u8,
}

Egc_Entry :: struct {
	using key: Egc_Key,
	used:      bool,
}

// Egc_Pool: clusters by index, deduplicated. Entries are never released one
// by one (cells are overwritten without telling the pool); a sweep frees
// what no cell uses.
Egc_Pool :: struct {
	pages:     [dynamic]^[_PAGE]Egc_Entry,
	count:     int, // entries ever handed out (the next fresh index)
	free:      [dynamic]u32,
	index:     map[Egc_Key]u32,
	asked:     int, // new clusters asked for since the last sweep
	// on_full marks in `live` every index a cell still uses; nil = never sweep.
	on_full:   proc(user: rawptr, live: []bool),
	user:      rawptr,
	allocator: runtime.Allocator,
}

egc_pool_init :: proc(pool: ^Egc_Pool, allocator := context.allocator) {
	if pool == nil do return
	pool^ = {allocator = allocator}
	pool.pages = make([dynamic]^[_PAGE]Egc_Entry, allocator)
	pool.free = make([dynamic]u32, allocator)
	pool.index = make(map[Egc_Key]u32, allocator)
}

egc_pool_destroy :: proc(pool: ^Egc_Pool) {
	if pool == nil do return
	for p in pool.pages do free(p, pool.allocator)
	delete(pool.pages)
	delete(pool.free)
	delete(pool.index)
	pool^ = {}
}

// egc_pool_reset forgets every cluster (no cell may refer to one any more);
// memory and the owner's hook stay.
egc_pool_reset :: proc(pool: ^Egc_Pool) {
	if pool == nil do return
	for p in pool.pages do p^ = {}
	pool.count, pool.asked = 0, 0
	clear(&pool.free)
	clear(&pool.index)
}

// egc_pool_alloc returns the index of runes (at most MAX_EGC_RUNES kept),
// the same one for the same runes. ok = false only when even a sweep leaves
// no room: the caller keeps the base character.
egc_pool_alloc :: proc(pool: ^Egc_Pool, runes: []rune) -> (index: int, ok: bool) {
	if pool == nil || len(runes) == 0 do return -1, false
	key: Egc_Key
	key.len = u8(min(len(runes), MAX_EGC_RUNES))
	copy(key.runes[:key.len], runes)
	if i, held := pool.index[key]; held do return int(i), true
	pool.asked += 1
	if len(pool.free) == 0 && pool.count == MAX_EGC_ENTRIES && pool.asked >= _SWEEP_EVERY do _sweep(pool)
	slot: int
	switch {
	case len(pool.free) > 0:
		slot = int(pop(&pool.free))
	case pool.count < MAX_EGC_ENTRIES:
		slot = pool.count
		if slot / _PAGE == len(pool.pages) do append(&pool.pages, new([_PAGE]Egc_Entry, pool.allocator))
		pool.count += 1
	case:
		return -1, false
	}
	_entry(pool, slot)^ = {key = key, used = true}
	pool.index[key] = u32(slot)
	return slot, true
}

// egc_pool_get: the runes of index, nil for one not in use.
egc_pool_get :: proc(pool: ^Egc_Pool, index: int) -> []rune {
	if pool == nil || index < 0 || index >= pool.count do return nil
	e := _entry(pool, index)
	if !e.used do return nil
	return e.runes[:e.len]
}

// egc_pool_live: clusters in use.
egc_pool_live :: proc(pool: ^Egc_Pool) -> int {
	return len(pool.index) if pool != nil else 0
}

@(private)
_entry :: proc(pool: ^Egc_Pool, index: int) -> ^Egc_Entry {
	return &pool.pages[index / _PAGE][index % _PAGE]
}

// _sweep frees every entry the owner does not mark live.
@(private)
_sweep :: proc(pool: ^Egc_Pool) {
	if pool.on_full == nil do return
	pool.asked = 0
	live := make([]bool, pool.count, context.temp_allocator)
	pool.on_full(pool.user, live)
	for i in 0 ..< pool.count {
		e := _entry(pool, i)
		if !e.used || live[i] do continue
		delete_key(&pool.index, e.key)
		e^ = {}
		append(&pool.free, u32(i))
	}
}
