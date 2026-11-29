package feature_session_core

// The shared memory objects of a session's image frames (D10), kept so that
// every viewer asking for the same frame gets a duplicate of one object and
// the pixels are copied into shared memory once. Keyed by the frame's content
// hash. The fds are read-only (shm_create) and the connection dups what it
// sends (ipc stream_send_fd), so closing an entry never touches what a viewer
// already holds.

import "core:sys/posix"
import shm "../../platform/shm"

PIXEL_CACHE_ENTRIES :: 16
PIXEL_CACHE_BYTES   :: 64 << 20

Pixel_Entry :: struct {
	hash:  u64,
	fd:    posix.FD, // -1 = free
	size:  int,
	used:  u64, // pixel_cache_use tick: the smallest is evicted first
}

Pixel_Cache :: struct {
	entries: [PIXEL_CACHE_ENTRIES]Pixel_Entry,
	bytes:   int,
	tick:    u64,
	creates: int, // shm objects made so far
}

pixel_cache_init :: proc(pc: ^Pixel_Cache) {
	for &e in pc.entries do e.fd = -1
}

// pixel_cache_creates: how many shm objects the cache made (tests read it).
pixel_cache_creates :: proc(pc: ^Pixel_Cache) -> int { return pc.creates }

// pixel_cache_bytes: total bytes currently held in cache (tests read it).
pixel_cache_bytes :: proc(pc: ^Pixel_Cache) -> int { return pc.bytes }

pixel_cache_len :: proc(pc: ^Pixel_Cache) -> int {
	n := 0
	for e in pc.entries do if e.fd >= 0 do n += 1
	return n
}

// pixel_cache_get returns the fd of hash's object, made from px when absent.
// The cache owns it (borrowed = true) unless px is larger than the whole byte
// budget: that fd is the caller's to close. ok = false: no shared memory.
pixel_cache_get :: proc(pc: ^Pixel_Cache, hash: u64, px: []u8) -> (fd: posix.FD, borrowed: bool, ok: bool) {
	pc.tick += 1
	for &e in pc.entries {
		if e.fd >= 0 && e.hash == hash && e.size == len(px) {
			e.used = pc.tick
			return e.fd, true, true
		}
	}
	fd = shm.shm_create(px) or_return
	pc.creates += 1
	if len(px) > PIXEL_CACHE_BYTES do return fd, false, true
	for pc.bytes + len(px) > PIXEL_CACHE_BYTES || pixel_cache_len(pc) == PIXEL_CACHE_ENTRIES do _evict_oldest(pc)
	for &e in pc.entries {
		if e.fd >= 0 do continue
		e = {hash, fd, len(px), pc.tick}
		pc.bytes += len(px)
		return fd, true, true
	}
	return fd, false, true
}

// pixel_cache_drop forgets hash: its image changed or went.
pixel_cache_drop :: proc(pc: ^Pixel_Cache, hash: u64) {
	for &e in pc.entries do if e.fd >= 0 && e.hash == hash do _free_entry(pc, &e)
}

// pixel_cache_clear closes every fd (the session ends).
pixel_cache_clear :: proc(pc: ^Pixel_Cache) {
	for &e in pc.entries do if e.fd >= 0 do _free_entry(pc, &e)
}

@(private = "file")
_evict_oldest :: proc(pc: ^Pixel_Cache) {
	oldest: ^Pixel_Entry
	for &e in pc.entries do if e.fd >= 0 && (oldest == nil || e.used < oldest.used) do oldest = &e
	if oldest != nil do _free_entry(pc, oldest)
}

@(private = "file")
_free_entry :: proc(pc: ^Pixel_Cache, e: ^Pixel_Entry) {
	posix.close(e.fd)
	pc.bytes -= e.size
	e^ = {fd = -1}
}
