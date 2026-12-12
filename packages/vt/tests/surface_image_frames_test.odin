package terminal_tests

// Frames for an image bound to an OSC 8400 surface: kept against LRU and the
// pixel budget, replaced only by a whole frame.

import "core:encoding/base64"
import "core:fmt"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import term ".."
import ext "../extension"
import vt_media "../../vt_media"

_surface_frame_apc :: proc(id: u32, w, h: int, pixels: []u8) -> string {
	enc := base64.encode(pixels, base64.ENC_TABLE, context.temp_allocator)
	return fmt.tprintf("\x1b_Ga=t,q=2,i=%d,f=32,s=%d,v=%d;%s\x1b\\", id, w, h, enc)
}

_surface_frame_px :: proc(ks: ^ext.Kitty_Extension, id: u32) -> []u8 {
	img := ext.kitty_graphics_get_image(rawptr(ks), id)
	return img.pixels if img != nil else nil
}

@(test)
test_surface_bound_image_survives_lru :: proc(t: ^testing.T) {
	tm: term.Terminal
	ks := _surface_image_test_init(&tm)
	defer term.terminal_destroy(&tm)
	term.terminal_feed_string(&tm, "\x1b]8400;10;5;1\x1b\\")
	for id in 1 ..= 2 * ext.MAX_KITTY_IMAGES {
		term.terminal_feed_string(&tm, fmt.tprintf("\x1b_Ga=t,q=2,i=%d,f=32,s=1,v=1;AAAAAA==\x1b\\", id))
	}
	testing.expect(t, _surface_frame_px(ks, 1) != nil, "the bound image is never the LRU victim")
	testing.expect(t, _surface_frame_px(ks, u32(2 * ext.MAX_KITTY_IMAGES)) != nil, "unpinned images still rotate")
}

// EC-1, EC-8: a short frame for a bound image is dropped, the last whole one stays.
@(test)
test_malformed_buffer :: proc(t: ^testing.T) {
	tm: term.Terminal
	ks := _surface_image_test_init(&tm)
	defer term.terminal_destroy(&tm)
	term.terminal_feed_string(&tm, "\x1b]8400;10;5;7\x1b\\")
	whole := [8]u8{1, 2, 3, 4, 5, 6, 7, 8}
	term.terminal_feed_string(&tm, _surface_frame_apc(7, 2, 1, whole[:]))
	v := ext.kitty_graphics_get_image(rawptr(ks), 7).version

	short := [4]u8{9, 9, 9, 9}
	term.terminal_feed_string(&tm, _surface_frame_apc(7, 2, 1, short[:]))
	term.terminal_feed_string(&tm, "\x1b_Ga=t,q=2,i=7,f=32,s=2,v=1;!!!!\x1b\\")
	term.terminal_feed_string(&tm, "\x1b_Ga=t,q=2,i=7,f=32,s=2,v=1;\x1b\\")
	testing.expect_value(t, ext.kitty_graphics_get_image(rawptr(ks), 7).version, v)
	testing.expect(t, string(_surface_frame_px(ks, 7)) == string(whole[:]), "the last whole frame stays")

	// An unbound image is refused the same way: kitty answers short data
	// ENODATA and stores nothing (graphics.c ABRT_INSUFFICIENT_DATA); it is
	// no longer zero-filled.
	term.terminal_feed_string(&tm, _surface_frame_apc(8, 2, 1, short[:]))
	testing.expect(t, _surface_frame_px(ks, 8) == nil, "unbound: a short frame is not stored")
}

// EC-2: invalid geometry for a bound image never reaches the store.
@(test)
test_invalid_dims :: proc(t: ^testing.T) {
	tm: term.Terminal
	ks := _surface_image_test_init(&tm)
	defer term.terminal_destroy(&tm)
	term.terminal_feed_string(&tm, "\x1b]8400;10;5;7\x1b\\")
	cases := [?]string{
		"\x1b_Ga=t,q=2,i=7,f=32,s=0,v=1;AAAA\x1b\\",
		"\x1b_Ga=t,q=2,i=7,f=32,s=-1,v=1;AAAA\x1b\\",
		"\x1b_Ga=t,q=2,i=7,f=32,s=8193,v=1;AAAA\x1b\\",
		"\x1b_Ga=t,q=2,i=7,f=32,s=6144,v=3456;AAAA\x1b\\", // 6K: above 16 MPx
	}
	for apc in cases do term.terminal_feed_string(&tm, apc)
	testing.expect(t, _surface_frame_px(ks, 7) == nil, "rejected before allocating")
	testing.expect_value(t, ks.total_pixel_bytes, 0)
}

// EC-17: frames with no viewer replace the one image in place; memory stays flat.
@(test)
test_headless_session_commit_coalesce :: proc(t: ^testing.T) {
	tm: term.Terminal
	ks := _surface_image_test_init(&tm)
	defer term.terminal_destroy(&tm)
	term.terminal_feed_string(&tm, "\x1b]8400;10;5;7\x1b\\")
	px: [64 * 64 * 4]u8
	for frame in 0 ..< 50 {
		px[0] = u8(frame)
		term.terminal_feed_string(&tm, _surface_frame_apc(7, 64, 64, px[:]))
	}
	testing.expect_value(t, ks.total_pixel_bytes, len(px))
	testing.expect_value(t, _surface_frame_px(ks, 7)[0], u8(49))
	count := 0
	for img in ks.images do count += 1 if img.id != 0 else 0
	testing.expect_value(t, count, 1)
}

_surface_shm_make :: proc(name: string, data: []u8) -> bool {
	c_name := strings.clone_to_cstring(name, context.temp_allocator)
	// shm_open's mode is a C vararg (an int) on Darwin, a mode_t elsewhere
	// (core:sys/posix sys_mman.odin).
	when ODIN_OS == .Darwin {
		fd := posix.shm_open(c_name, {.CREAT, .EXCL, .RDWR}, u32(0o600)) // a C int
	} else {
		fd := posix.shm_open(c_name, {.CREAT, .EXCL, .RDWR}, posix.mode_t{.IRUSR, .IWUSR})
	}
	if fd < 0 do return false
	defer posix.close(fd)
	if posix.ftruncate(fd, posix.off_t(len(data))) != .OK do return false
	ptr := posix.mmap(nil, uint(len(data)), {.READ, .WRITE}, {.SHARED}, fd, 0)
	if uintptr(ptr) == ~uintptr(0) do return false
	copy(([^]u8)(ptr)[:len(data)], data)
	posix.munmap(ptr, uint(len(data)))
	return true
}

_surface_shm_exists :: proc(name: string) -> bool {
	fd := posix.shm_open(strings.clone_to_cstring(name, context.temp_allocator), {}, {})
	if fd < 0 do return false
	posix.close(fd)
	return true
}

// EC-8: an SHM object (named for session 0) smaller than the frame is dropped for a bound image.
// macOS rounds a shared memory object up to whole pages (16 KiB here), so the
// frame is larger than one page and the short object is a few bytes.
@(test)
test_shm_short_file_safety :: proc(t: ^testing.T) {
	tm: term.Terminal
	ks := _surface_image_test_init(&tm)
	defer term.terminal_destroy(&tm)
	term.terminal_set_media_loader(&tm, vt_media.loader())
	term.terminal_feed_string(&tm, "\x1b]8400;10;5;7\x1b\\")
	pid := int(posix.getpid())
	whole_name := fmt.tprintf("/term-shm-%d-0-w%d", posix.getuid(), pid)
	short_name := fmt.tprintf("/term-shm-%d-0-s%d", posix.getuid(), pid)
	whole := make([]u8, 128 * 128 * 4, context.temp_allocator)
	for &b, i in whole do b = u8(i)
	testing.expect(t, _surface_shm_make(whole_name, whole), "shm whole")
	testing.expect(t, _surface_shm_make(short_name, whole[:4]), "shm short")
	defer posix.shm_unlink(strings.clone_to_cstring(short_name, context.temp_allocator))

	send := proc(tm: ^term.Terminal, name: string) {
		enc := base64.encode(transmute([]u8)name, base64.ENC_TABLE, context.temp_allocator)
		term.terminal_feed_string(tm, fmt.tprintf("\x1b_Ga=t,q=2,t=s,i=7,f=32,s=128,v=128;%s\x1b\\", enc))
	}
	send(&tm, whole_name)
	testing.expect(t, string(_surface_frame_px(ks, 7)) == string(whole), "whole frame from shm")
	testing.expect(t, !_surface_shm_exists(whole_name), "a read object of this user is unlinked")
	send(&tm, short_name)
	testing.expect(t, string(_surface_frame_px(ks, 7)) == string(whole), "short shm frame dropped")
}
